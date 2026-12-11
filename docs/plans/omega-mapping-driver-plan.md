# Plan L: the Omega's whole mapping, layers included, inside GDHub's driver (extends Plan K)

The owner on 2026-12-10, from 10:44 to 10:57:
- "is not just a keyboard issue; mapping is not prioritised. This is the main issue. Mapping should take priority over everything else"
- "mapping needs to go into drivers, because it looks macOS prioritise drivers in some app"
- "do next with layers"

This plan comes from a read-only design pass over the code at build 25. Nothing under `Dext/`, top-level `Shared/` or project.yml's driver block changes until the owner approves. Anything marked **(unverified)** goes to Plan K's K1 probe. Plan K is in `omega-keys-driver-plan.md`.

## The decision in brief

1. **Plan K, not this plan, stops "does both" in GeForce NOW.** The extra keys leak because programs read the receiver's interface 1 directly. Once Plan K's K2 claims that interface, those programs see only GDHub's virtual keyboard. The engine already computes that keyboard's keys with layers, and GeForce NOW reads GDHub's keyboard (`driver-keyboard-mouse-plan.md`, "Works in both"). So GeForce NOW follows the mapping with layers from **K2** (Developer switch) or **K3** (default), with the engine still mapping.
2. **What the mapping in the driver adds on top:**
   - **Steadier latency.** The engine path under Game Mode measured p50 0.59 ms, p99 1.76 ms and worst 7.16 ms. The Envision's driver path measured p99 225 µs and max 346 µs (`receiver-takeover-plan.md`).
   - **Fewer hops for keys.**
   - **It keeps working if the engine restarts.**
   - **One C implementation of the mapping** for both paths.
3. **What it does not change:** the O7l debounce (10 ms press, 30 ms release) still sets the paddle and shifter latency. The shifter-and-button race needs its own rule wherever the mapping runs (§ Timing).

**Recommended order:**
1. Plan K's K0–K3, with K2 amended as below so nothing is thrown away.
2. The owner plays in GeForce NOW.
3. L0, which is worth having either way.
4. Then decide on L1–L5: about 22–28 working days and two more driver replacements.

## Where each part runs (end state)

| Process | What runs there |
|---|---|
| **Process 1** (unchanged) | GDHub's driver as today: the Envision tap, the pad, the keyboard, the mouse |
| **Process 2** (new, same bundle) | A full second GDHub driver stack for the Omega: its own root, user client, pad, keyboard and mouse, plus `GDHubUSBClaim`. The claim takes the receiver's interface 1 (keys, touch, consumer) and interface 5 (the Xbox-protocol pad, IN endpoint only). A crash there takes down only the Omega's devices; the Envision is unaffected |
| **Engine** | Profiles and app switching. It compiles the mapping (GDHM v3) and uploads it on every change. Also: Learn, the UI mirror (the driver pushes raw keys, layers and zones back), the hold-back gates (GDHub in front, Developer run, editing grace, pushed as a gates word), the arbiter, status, and, for now, the stick-as-pointer and Trackpad mode |

**Why both interfaces have to be in the driver:** a mapping's output must be posted by the process that owns the output devices, and DriverKit has no call from one driver process into another (unverified). So the pad state (interface 5) and the keys (interface 1) must sit in the same process as the outputs.

**What the driver does with each report**, on one queue:
1. Decode the XInput report, the key list, the touch report and the consumer report.
2. Debounce.
3. Turn learned keys into controls.
4. Work out shifters and layers ("last held decides"; each control keeps the layer it was pressed in).
5. Hit-test the touch zones.
6. Apply the hold-back gates.
7. Post to the virtual pad, keyboard and mouse.

Each step is a C port of exactly what the engine does today (`OmegaPad`, `LayerTracker`, `OutputRouter`, `TrackpadZoneRunner`, `OutputPoster`).

**Other identities:** 3A29 (the PlayStation position) and the cable (3A27/3A28) are not matched. They stay as today.

## The mapping format: GDHM v3

- **Why a new version:** "v2" is already taken (remap-step2), and v1 has no keys, mouse, layers, zones or Omega source.
- **Where it lives:** `Shared/GDHubMap.{h,c}`, separate from the Envision's `GDHubXlate`, so the Envision stays on v1 untouched.
- **Container:** the same as v1 (magic GDHM, CRC).
- **Sections:** report placements (the DualSense encodings from PS6), controls, picks (per control and layer: pad item, trigger, nothing, key + modifiers, media, mouse button, wheel, own key "as sent", shifter n, TrackPad Shifter), sticks per layer, zones, and learned keys.
- **Encoder:** `OmegaMapEncoder` in the engine. A mapping the encoder can't express stays on the engine path and says why.
- **Parity:** the driver (C) and the engine (Swift) must give byte-identical output for every press. Tests:
  - pins;
  - golden sequences generated from the Swift oracle;
  - 10,000+ random mappings × 500 random events, 2 ms phantoms included;
  - replays of the owner's recordings (identifiers removed);
  - a validator fuzz.
- **In the field:** the engine also compares the driver's output while running (SHADOW). Any mismatch falls back to the engine path.

## Timing

- **Event model.** Each event carries the kernel's timestamp, and deadlines are applied in order. A late timer changes *when* an output goes out, never *what* it is.
- **Debounce in C** uses the same rules. Two Swift defects get fixed first (L0):
  - two reports settling together are delivered in random order;
  - a late timer can drop a real press.
- **Shifter and button in the same millisecond** (owner question Q-L1). A face button arrives at once, but a paddle shifter counts only after 10 ms, so the button lands in Base.

  | Option | What it does | Cost |
  |---|---|---|
  | **A (recommended)** | A button pressed while a shifter is still settling waits up to 10 ms and lands in the shifter's layer | Up to 10 ms, only in that window |
  | B | Shifters count after 4 ms | Narrows the window; does not close it |
  | C | As today | — |

- **Letting go:** releasing a key always lets go of exactly what went down, even after the shifter was released.
- **Mapping swap mid-hold:** keys and mouse let go of everything. Held controls send nothing until let go (as today).
- **Controller sleep or off:** everything lets go and the pad goes neutral. Mac sleep does the same.

## Safety and fallbacks

**Regimes, chosen by the engine; rollback without a rebuild:**

| Regime | Driver | Engine |
|---|---|---|
| R0 | Process 2 absent, old, declined or unarmed | Exactly today's path |
| R1 | Holds the interfaces, forwards raw reports, and in SHADOW computes and compares | Maps and posts |
| R2 | Maps and posts | Gates, arbiter, pointer and trackpad, mirror |

**Falling back to R0/R1** happens on:
- a lost claim;
- a driver restart (new nonce);
- a refused mapping or a failed self-test;
- SHADOW/LIVE mismatches (3 in 10 s);
- stalled post counters.

**Levers, from lightest:**
1. `omegaPath=engine`;
2. `omegaKeysPath=shared` plus a controller off/on;
3. a `GDHUB_CLAIM_DECLINE=1` build;
4. the full rollback (RB1–RB7), ending both driver processes.

**The engine gone** (owner question Q-L2):

| Option | Behaviour |
|---|---|
| (a) | Pad and keys stop after 30 s |
| **(b) (recommended)** | Pad and keys keep running with the last mapping and gates until the engine returns or the controller goes off |
| (c) | Plan K's K4 passthrough keyboard |

**Always:**
- **Nothing is sent to the controller.** IN endpoints only; no clear-stall, alternate setting, device request, OUT pipe, SET_IDLE or SET_PROTOCOL. A source scan pins this.
- **The driver process is never killed.** An update ends both processes through their own selector.
- **The owner approves every change** under `Dext/`, `Shared/` and project.yml's driver block.
- **Public repository:** no identifiers.

## Phases

The Plan K amendments, then L0–L6:

| # | Phase | Status |
|---|---|---|
| K0 | The owner's approval; read-only facts with the controller on | ▶ current |
| K1 | Plan K's Q1–Q8, plus Q9–Q19 below, in GDHub's own driver (K1b, 2026-12-10: the separate throwaway probe could not be signed, so its checks moved into the real driver; see omega-keys-driver-plan.md, "K1b as built") | built and compile-checked, not installed |
| K2 | Process 2 as a second driver stack: claims interface 1 only and forwards raw reports (the owner's "Go as recommended", 2026-12-11 14:19, Plan K's D1 (a); interface 5 moves into the driver at L3). The engine still maps and posts on process 1. Off by default. **First point at which GeForce NOW follows the layers (Developer switch)** | planned |
| K3 | On by default, plus the status wording (after a mockup) | planned |
| L0 | Swift only: the two debounce fixes, a pure output-hold model taken out of the poster, the `OmegaOracle` harness, the race rule (Q-L1), replay fixtures. 2–3 days, `--same-build` | planned |
| L1 | `Shared/GDHubMap.{h,c}`, the encoder and all parity tests. On a branch, no install. 6–8 days | planned |
| L2 | App only: the engine posts the Omega's outputs on process 2's pad, keyboard and mouse. 3–4 days | planned |
| L3 | One driver build with L4 (the owner's "One update"; the first build after K2's, since 26 and 27 went to K1b): the C core in the driver in SHADOW (computes, posts nothing, compares), interface 5 claimed (the arm's interface list gains 5, no protocol change), supervisor. 5–6 days. Template "Omega 20. Layers in the driver, shadow: play 10 minutes" (pass: 0 mismatches) | planned |
| L4 | The same driver build as L3: LIVE, with the driver posting, switched on by the engine. 5–7 days. Templates "Omega 21. Every Button Shifter, layer pick and zone on the driver path", **"Omega 22. GeForce NOW follows the layers (driver path, in a stream)"** and "Omega 23. Off/on, Mac sleep and an engine restart" | planned |
| L5 | App only: the driver path by default, after a mockup. 0.5–1 day | planned |
| L6 | Results in the protocol doc, omega-plan.md and HANDOFF | planned |

## What K1 must also answer

| Q | Question |
|---|---|
| Q9 | Does a USB match win interface 5, and does its IN pipe stream under a driver without a start message? |
| Q10 | Can both claims share one queue, and in what order and with what latency? |
| Q11 | Does a second server name give a second process? Can process 2 create virtual HID devices? |
| Q12 | A second GDHub keyboard: does the Keyboard Setup Assistant appear, does GeForce NOW read it, do modifiers combine across keyboards? |
| Q13 | CPU at about 490 XInput and 900 touch completions a second (estimate 1–3 % of a core) |
| Q14 | A shared-memory mirror ring |
| Q15 | What a driver crash does. The owner's crash word was for the throwaway probe, which no longer exists; the real driver has no crash selector, so this stays open |
| Q16 | `bInterval`, and the reads that must be outstanding |
| Q17 | Sleep and wake order |
| Q18 | Do the claims run with no client connected? |
| Q19 | Does the engine's own open of interface 5 fail cleanly while the driver holds it? |

## Risks

- **The C core's size and parity drift** (about 1,500–2,500 lines). Mitigations: the oracle, random tests, the shadow soak, live comparison.
- **PS6 is a hard dependency:** the DualSense encodings and the keep-alive.
- **Two GDHub keyboards and mice** show in System Settings.
- **One off/on after every reboot or engine start** while the controller is on (arming).
- **The pointer and trackpad** keep the engine hop for now.
- **A development profile only** (`transport.usb`), so GDHub stays personal-use.

## Questions for the owner

| # | Question |
|---|---|
| Q-L0 | Plan K's K0–K3 first, play, then decide on L1–L5? (recommended) |
| Q-L1 | The race: A, B or C |
| Q-L2 | With the engine gone: (a), (b) or (c) |
| Q-L3 | Is a second "GDHub Virtual Keyboard" and "Mouse" in System Settings acceptable? |
| Q-L4 | Keep the pointer and trackpad in the engine for now? |
| Q-L5 | L3 and L4 as two driver installs (safer) or one? |
| Q-L6 | May the throwaway probe crash itself once (never GDHub's real driver) to see what macOS does? |
| Q-L7 | Order against remap-step2's S5–S7 and the PS4/PS6 driver steps |

## The owner's answers (2026-12-10, 13:00–13:09)

| Question | The owner's answer | What it means |
|---|---|---|
| Start (Q-L0) | **"K1, then all of K and L"** | K1 → K2 → K3 → L0 … L6 straight through, no stop to decide after K3. Each driver install is still asked first |
| Engine gone (Q-L2, Plan K's K4) | **"Keep last mapping"** | (b): pad and keys keep running with the last mapping and gates until the engine returns or the controller goes off (from L4). Before L4 the keys pause until an off/on; K4 (passthrough) is not built |
| Shifter race (Q-L1) | **"As today"** | (C): no hold; a button pressed while a shifter is still settling goes out at once (may land in Base); logged only. L0's race rule is not built |
| Second keyboard and mouse (Q-L3) | **"Yes, that's fine"** | Process 2 (2P) with its own pad, keyboard and mouse |
| Driver updates for L3/L4 (Q-L5) | **"One update"** | L3 and L4 ship as one driver build (SHADOW then LIVE switched by the engine, not by a second install) |
| Probe crash (Q-L6) | **"Yes, the probe only"** | K1's throwaway probe may crash itself once on purpose (Q15); never GDHub's real driver |
| Pointer and trackpad (Q-L4) | **"Driver too"** | Stick-as-pointer and Trackpad mode move into the driver as well (adds days to L4; the engine's delegated pointer path is not built) |
| Order (Q-L7) | **"Omega driver first"** | K1–K3 now; the PS6 pieces Plan L needs are built inside it; the Envision's remap S5–S7 after |
