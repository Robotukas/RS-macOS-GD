# SCUF Omega support

Status: **plan v3, approved by the owner 2026-12-06 00:02 ("OK, apprall", with V3-Q1 yes, V3-Q6 yes while mapped, V3-Q8 the game in front only); reviewed by three reviewers, folded in.** Plan v2 was approved by the owner 2026-12-05 12:57 ("apprall"), with mockup A v2; v1 was reviewed by four independent reviewers (0 blockers, 52 should-fix, 30 nits, answered below). **What v3 changes is in the section "Plan v3 (after O2)" right below; everything it does not name stands as in v2.** O1 is built; O2's findings are in "Results".

- **This file** is `docs/plans/omega-plan.md`, committed 2026-12-05 with the protocol doc, the captures and mockup A.
- **Now:** O1 (listening tools). Questions 1–3 were not answered in chat; each is asked inside its own row (the consent ask), so O1 builds all seven listening rows. Mockup A: `docs/mockups/omega-discovery.html`, v2, approved with the plan.
- **The owner's notes on mockup A v1 (2026-12-05) are folded in:** the Omega is listed as a second controller from O1, and the Developer picker is split per controller (see "Answers").
- **What an "apprall" covers:** O1–O8 and O11, stopping wherever the owner's hands are needed and at the end of O2 (the gate and the OK on plan v3), at each mockup, and at each question. It never covers O9 (driver) or O10 (vendor channel); each needs its own word.
- **Driver:** nothing in `Dext/`, `Shared/` or project.yml's driver block changes before the owner says so. Driver build 25 stays through O8, and every install up to there is app-only (`--same-build`). A driver change is O9 and follows receiver-takeover-plan §7.1.
- **Other work in flight:** see "Working beside the other plans". Remap-step2 S5–S6 stay on a branch while any O phase still needs an app-only install.
- **Progress line:** counts the `## Phases` ledger from the owner's approval on. N is 10 (O0–O8 and O11). O9 and O10 join N only when the owner says yes to them; otherwise they are marked skipped.
- **Facts about the receiver:** `docs/protocol/omega-receiver.md`, raw files in `scuf-omega/captures/`. Both were committed on 2026-12-05 after a scan by hand with the checks of safety rule 7 (the receiver's live serial read into memory and searched for, home paths, e-mail addresses, location ids, the host name). The scan script itself is built at the start of O1, before the next commit of run data.

## Plan v3 (after O2)

The owner, 2026-12-05: "We need to ensure all G1-G5 works and profile, same like Envision pro"; then "I remaped G1-G5 to 1-5 on mobile app. and it works"; and at 23:36, "Yes, write plan v3". This section is the O2 gate's answer and what it changes in v2. Every fact here was measured on the owner's Omega on 2026-12-05 (`docs/protocol/omega-receiver.md`, "Results" here) unless it says "not measured". v3 was reviewed by three independent reviewers (code truth; the owner's rules and safety; design gaps): 3 blockers and 31 should-fix or nit findings, all folded in (V3.9 says where).

### V3.0 What changes for you (replaces "Then you play with the Omega (O3, O4)" for the PC position)

- **You play with the controller's switch in the PC position.** In that position the Omega works on the Mac **only through GDHub**: macOS has no driver for its game pad, so with GDHub's engine off (or `disabledDevices` set) it is not a game pad at all. Games see GDHub's pad only, never the Omega itself: no double input from the pad. Today that pad is an Xbox pad (A B X Y); the owner asked for PlayStation buttons (2026-12-07), which `docs/plans/ps-pad-identity-plan.md` adds (a DualSense identity).
- **G1–G5:** with your SCUF-app setting (G1–G5 = keys 1–5), GDHub reads them and puts them where the Envision's G1–G5 are. Profiles are per controller (V3-Q2): the Omega starts with its own Default, so its G-keys do what you bind them to in the Omega's own profiles once its Mapping mode exists (O7); until then they keep typing their digits (V3-Q6: a digit is silenced only while GDHub maps that G-key). The digits 1–5 stop reaching games (V3-Q6 says when exactly), except in programs that read the keyboard device themselves (V3.3, "What the silence cannot do").
- **What is not like the Envision** (said plainly):
  - **Profile** sends nothing GDHub can see, in any position. So no profile stepping, no Profile + G1–G5, no light per profile, no Profile-held silence. V3-Q8 asks what should switch GDHub's profiles on the Omega instead.
  - Pressing Profile still steps the **controller's own** profiles. G1–G5 keep sending keys 1–5 in every one the run visited (P5). What the paddles and side buttons copy changes with that profile, which GDHub cannot see.
  - A G2, G3 or G4 left on its **built-in** function does nothing on the Omega: its digit is silenced and the Omega sends no volume key with your setting. It acts once you map it. The Mapping menu says so for the Omega.
  - The paddles and side buttons stay copies of the D-pad and A/B unless SCUF's app can give them keys too (V3-Q4).
  - The touchpad is one button in this position: both halves click as Back, the same signal as Create, and touch sends nothing (P6). Its two zones work only in the PlayStation position.
- **Timing:** the Omega's Xbox channel sends about 490–650 packets a second (measured), against about 1000 for the Envision.

### V3.1 What O2 found (the gate)

| | PlayStation position (receiver 3A29, cable 3A27) | PC position (receiver 3A2A, cable 3A28) |
|---|---|---|
| Game pad | HID game pad, report 0x01, 250/s; macOS's own HID driver | Xbox protocol (XInput) on USB interface 5 (class 255/93/1, IN endpoint 0x84, 32-byte packets), **no macOS driver**; about 490/s at rest (probe), about 650/s in the 20:23 run |
| ✕ ○ □ △, L1 R1, L3 R3, Create, Options, PS | own bits | A B X Y, LB RB, LS RS, Back, Start, Guide |
| L2 / R2 | analogue bytes and digital bits | analogue bytes only (a press is "past half") |
| D-pad | hat | four bits |
| Touchpad | one click bit for both halves; touch position bytes 32–39 | click = **Back**, the same bit as Create, for both halves; **no touch position** (P6, Omega 9 at 01:09: only report 0x02's self-moving bytes change; the pointer does not move) |
| Paddles | copies of ✕ □ △ ○ (the controller's profile) | copies that **change with the controller's own profile** (blue: A X Y B; red: A, D-pad ←, D-pad →, B; green: D-pad ← ↑ ↓ →; Omega 3 at 00:43) |
| Side buttons | copies of L1 / R1 | copies that change with the profile (blue: LB/RB; red: X/Y; green: A/B) |
| **G1–G5** | **nothing at all** | **with the owner's SCUF-app setting: keyboard keys 1–5** (top-row, usages 0x1E–0x22) in the key list (report 1, bytes 2–16) of the receiver's HID keyboard interface; held while held. Factory default: G2/G4 = Consumer volume down/up (0xEA/0xE9), G1/G3/G5 nothing |
| **Profile** | nothing | **nothing on any channel**; only the controller's light changes |
| Battery, rumble | not in any report; the Omega has no rumble | same |

**The gate's answer (proposed; V3-Q1): support the PC position first.** It is the only connection in which the G-keys have an identity of their own. The PlayStation position stays listed and readable (monitor, listening rows) and becomes a second identity later, inside O8, on the owner's word (its game pad is the easier one; its touch position tells the touchpad's halves apart). Bluetooth is not available on the Mac. **O3 reads the receiver (3A2A) only**; the cable in the PC position (3A28) is listed and logged as "seen, not read" until P3 shows how the two behave together (at 18:45 the receiver kept a stream while the cable carried the presses).

**From v3 on, GDHub leans on one onboard setting of the controller:** the owner's own SCUF-app assignment of G1–G5 to keys (it lives in the controller's onboard profile). "Why" is amended accordingly; GDHub still ignores the controller's profiles otherwise.

### V3.2 The Omega's frame in the PC position (replaces §2's Omega column for this identity)

Built from two sources into the canonical `GamepadFrame` of §2 (unchanged for the Envision):

| Canonical place | Source |
|---|---|
| `x`, `y` / `z`, `rz` | XInput bytes 6–7, 8–9 / 10–11, 12–13, int16 little-endian; **Y and RY negated** (XInput is up-positive, the frame down-positive, as `PassthroughPadMapper` reads it), −32768 clamped to −32767 |
| `lt`, `rt` | bytes 4, 5: `(v << 2) \| (v >> 6)` (255 → 1023) |
| `hat` | byte 2 bits 0–3 (up, down, left, right) → 0 N … 7 NW, 8 none; opposite bits together → that axis none |
| buttons 1–4 | A (3.4), B (3.5), X (3.6), Y (3.7) |
| buttons 5–6, 7–8, 9–10, 11 | LB RB (3.0, 3.1), Back Start (2.5, 2.4), LS RS (2.6, 2.7), Guide (3.2) |
| **buttons 12–16 (G1–G5)** | **the keyboard interface's key list**, by the G-key sources below |
| button 17 (Profile), 18–19, extra bits | never in the PC position |

- **G-key sources are numbers, from one place.** They are derived once at load from the description's `signals` rows (the pcMode group: "key 1" → g1 …), as `(page, usage)` pairs, with a test that pins g1–g5 to page 7, usages 0x1E–0x22, and that the two never disagree. Each G-key may have more than one source: G2 and G4 also list their measured factory Consumer usages (0xEA, 0xE9), so they still register if the controller is back on its factory setting.
- **The G-keys land on the Envision's G-key places (buttons 12–16; `ControlMapping` g1–g5).** Profiles are per controller (V3-Q2), so the Omega's G-keys take the Omega's own bindings (its Default in O3; its own profiles from O7). Putting them on the same canonical places keeps every mapping tool, the learn thresholds and the encoder working unchanged.
- **The layout guard** (v2 §1 cannot apply: interface 5 has no HID descriptor): at open, the interface must be class 255/93/1 with an IN endpoint of 32 bytes; the decoder takes only packets with byte 0 = 0x00, byte 1 = 0x14 and length ≥ 20, and counts the rest in the meter (they never feed presence). The key list is guarded by the keyboard interface's descriptor SHA-256 (025aa60f…). On any difference the device is not decoded and its status says "unknown layout".
- **The decoder** (`input.format: "xinput-20"`, a fixed decoder like the Envision's `canonical-0x06`) is pure and engine-safe, allocates nothing, and a test pins its bit table against `HIDReportDescriptor.xinputButtons`. Tests use recorded packets of the owner's runs (no identifiers).
- A controller held still with still sticks gives equal frames, which the sink drops as today (`VirtualPadSink.swift:568`); stick jitter makes new frames as on any controller.

### V3.3 The engine reads the Omega in the PC position (replaces §4's reader for this identity)

**One queue.** Both readers deliver on `vhidQueue`, where `router.step`, `sink.submit`, presence and the arbiter already run. The merged Omega state (the last XInput packet and the G-key bits) is confined to that queue.

**`XInputPadReader`** (engine): the measured recipe (IOUSBHostInterface; the IN endpoint by `IOUSBGetNextEndpointDescriptor`; the buffer from `ioData(withCapacity:)`; `completionTimeout` 0; no start message; `destroy()` to close).
- **Written apart from the app's backend**: the app's `DevUSBHostBackend` is `@MainActor` and listens on the main run loop, which the engine (parked in `dispatchMain()`) never runs. The engine's version has no main actor and no run loop: notifications by `IONotificationPortSetDispatchQueue` on `vhidQueue`, the interface created with `queue: vhidQueue` and an interest handler for termination. Only the pure parts are shared (`DevUSBInterfaceSelect`, the endpoint walk); the app's backend stays as it is.
- **IN endpoint only**: no OUT endpoint, no control request, no configuration change. `ListeningSafetyTests`' IN-only scans are retargeted to the file that holds the IOUSBHost calls (the engine's and the app's, by name); presence, arbiter and reset calls live in another file so the scan's token list stays honest. Both files and `HIDReportDescriptor.swift` join `EngineIsolationTests.files()` by name.
- **The hot path decodes in place** from the IOData buffer before resubmitting; no `Array` per packet. The completion block per request is an accepted allocation; the "no allocation" test covers the decoder and the frame build.
- **When the interface goes away** (receiver unplugged, the switch moved, Shadow or a VM taking the receiver, Mac sleep, an abort it did not cause): it destroys the interface once, presence goes asleep, the last packet is reset to neutral, and it waits for a new match. A refused open is retried with a capped backoff (0.5, 1, 2, 5 s), logged once. No callback touches a destroyed interface. Fake-backend tests: termination mid-read, error storms, rematch, refusal.

**`KeyListReader`** (engine): the receiver's HID keyboard interface (page 1, usage 6; matching always vendor, product and usage pair, from the description), opened non-exclusively and scheduled on `vhidQueue`.
- Its callback returns at once for any report other than ID 1 (report 0x02 runs at about 900/s), before any decode, log or allocation.
- It decodes the key list with the shared `HIDReportDescriptor` (key lists are presses since 35df7e5) and sets buttons 12–16 by the G-key sources.
- **A key-list frame is made only while the XInput reader is open, live and the Omega drives the pad.** Otherwise key changes are dropped and counted. The G-key bits are cleared when presence leaves active, when the keyboard interface goes away, and on wake; only a fresh key-list report sets them again.
- **Input Monitoring:** a HID keyboard is the kind of device macOS gates (`InterfaceFourReader` avoids keyboards for this reason). The engine logs `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` and the open result at start (P1). If refused, the reader stays closed and the owner is asked to allow GDHub under Input Monitoring in System Settings (the owner's hands).

**The interface takes one opener.** While the engine holds interface 5, nothing else can open it.
- **Listening rows** use a **new, read-only interface lease** on the engine link: "release interface 5 of device D" and "take it back". It is separate from the controller lease and from `DevInputPathControl`: it carries no controller operation, no consent, never touches `ControllerTakeover` or the Envision's hold. The engine answers only after its reader's `destroy()` has returned, and the run starts its tap only after that answer. It ends on Stop, the run's end, Back past the first step and the app's connection lost; the engine then reopens under the retry rule. `ListeningSafetyTests`' two no-lease pins are amended for this one request by name, and a source scan pins that listening rows never reference `DevControllerLeasing`, `EngineLeaseSource` or `ControllerOp`. Tests: an Omega row with the Envision's hold engaged is neither refused nor restores the Envision; the pad goes neutral through the arbiter for the lease's length.
- **The input monitor** (mockup C) gets a **mirror** from the engine (V3-Q5): a subscription on the engine link, only while subscribed, ended with the connection. Every button, hat, trigger-past-half and key-list edge is sent with its engine timestamp; only stick-only changes are capped at 100 a second, so no tap is lost. **Mockup C v2** (the chip "read by the engine", the PC position's sources, the paused state if V3-Q5 says pause) is made, stored in `docs/mockups/` and approved before the monitor's O3 code.

**`KeyMute`** (engine; a new type **beside an unchanged `ConsumerKeyMute`**, sharing only the service access; `ConsumerKeyMuteTests` unchanged): `UserKeyMapping` on the receiver's keyboard service, mapping the G-key usages to 0 (page 7: `0x70000001E` … `0x700000022`, in `ConsumerKeyMute`'s `(page << 32) | usage` form).
- **Which digits:** as V3-Q6 answers (only while GDHub maps that G-key, as the Envision's G2–G4 follow "if mapped, it means it is mapped"; or all five always).
- **Armed only while** the KeyListReader is open and the XInput reader is open and receiving; cleared when either closes, so the owner never loses a digit with nothing in its place.
- **Never mid-press:** a set or clear waits until no G-key usage is held (a time limit, logged), so no digit sticks down or loses its key-up.
- **Cleared on every way out:** `KeyMute`'s clear joins `EngineShutdownSequence` after `clearVolumeKeys`, and the XInput reader's `destroy` joins the endpoints' stop. **With the Omega disabled, the engine still runs `KeyMute` once with an empty set**, which clears a mapping a crashed engine left, then stops it.
- **Its match** always carries VendorID, ProductID and the usage pair; tests with a fake system holding the owner's own keyboard and a second Corsair device show they are never written.
- **What the silence cannot do:** it acts in macOS's event system. Programs that read the keyboard device themselves (a raw-HID game, a streaming client such as Shadow or GeForce NOW, SteelSeries' software, which holds that interface open) still see 1–5. P2 records this as the expected leak; V3-Q6 says it.
- **Undo after a rollback past O3, or if a digit stays silent:** unplug the Omega's receiver and plug it back in (the property lives on the service), then check that G1 types "1". The scoped command, never a bare `--set`: `hidutil property --matching '{"VendorID":0x1b1c,"ProductID":0x3a2a,"PrimaryUsagePage":1,"PrimaryUsage":6}' --set '{"UserKeyMapping":[]}'`. Added to "Install and undo" and HANDOFF.

**Presence** in the PC position: XInput packets flow continuously while the controller is linked. What the receiver sends while the controller is off or asleep, and whether a held G-key's key-up arrives at power-off, is **not measured** (P3).

**Off switch:** `disabledDevices: ["omega"]` stops both readers (the interface is never opened) and leaves `KeyMute` cleared.

The rest of §4 stands: `PadArbiter`, the stand-down by mapping offer (the driver is never offered an Omega mapping), Envision-only parts armed by capability, status `devices`.

### V3.4 Phases (the ledger's O2, O3 and O8 change)

- **O2 (now):** the listening sittings left: **P3–P6** (listening only; new rows are built and installed app-only, each install asked first). Then V3-Q1, V3-Q6 and V3-Q8, and **the owner's OK on plan v3**. Nothing of V3.3 is built before that OK.
- **O3, PC position**, after the OK and V3-Q6 = Yes: **first P1 and P2** (each an asked install; P2's probe is removed by a later asked install), then V3.2–V3.3, the arbiter and the rest of v2's O3. The O3 install is judged by P1's log.
- **O5, O7:** as v2 (per-device files; the Omega's own drawing and Mapping mode, so its G-keys can differ from the Envision's).
- **O8 shrinks:** paddles and side buttons get places of their own only if SCUF's app can give them keys (V3-Q4, a row first); the touchpad has no place of its own in the PC position (P6: one button, Back); Profile moves to O10 or V3-Q8's answer; the PlayStation position as a second identity on the owner's word.

### V3.5 Checks before and at the start of O3

Listening only, **in O2** (saved templates with every answer, Back, "Something else" and "Not sure", named by number and title as the picker shows them):
- **P3. Omega 4 in the PC position:** off, on, sleep and wake with the XInput stream and the key list recorded; **G1 held while switching off** (does its key-up come?); the cable plugged in while on wireless (which stream carries the presses).
- **P4. Who else opens interface 5:** a PC-position version of Omega 6 whose match has **no** `usbInterfaces` (so GDHub's own tap does not hold the interface during the row). The owner starts Steam, Shadow and GeForce NOW in turn; a registry-only step records interface 5's holders (process names) before and after each; ✕ and G1 are pressed in each, with every outcome listed.
- **P5 (done 2026-12-06 00:43, Omega 3: keys 1–5 in every own profile visited). G1–G5 in each onboard profile:** an Omega 8 variant in the PC position: G1–G5 once, Profile pressed, the light asked, again, three times; the light put back to the start colour at the end.
- **P6 (done 2026-12-06 01:09, Omega 9: one button, Back; no touch). The touchpad in the PC position:** one finger left, one finger right, click left, click right, reading report 0x02; and whether the Mac's pointer moved.

**In O3, after the OK** (each install asked first, files copied before and compared after, the 30 s watch):
- **P1. The engine may open both interfaces** as a LaunchAgent: the O3 engine logs interface 5's open result, the keyboard interface's open result and `IOHIDCheckAccess` once at start; a refusal keeps that reader closed and the Envision unaffected.
- **P2. The silence works and leaves the raw report:** a probe that **sets the mapping** (a system change, on V3-Q6's Yes), in its own row: "Omega <n>. Keys 1–5 switched off for G1 (changes a Mac setting; not listen-only)", with the consent ask, a text box in the row that holds focus, G1 pressed, G1 held while the mapping is set, G1 held while it is cleared; and a second reader of the raw key list (`hidcap 1B1C:3A2A`) still showing key 1 (the expected leak). Every ask lists: Nothing was typed / "1" was typed once / "1" kept repeating until I pressed a key / "1" kept repeating after that / The key list showed nothing / Something else / Not sure. The mapping is cleared on Stop, on Back past its step, at the run's end and when the app quits.

### V3.6 Safety rule changes (on the owner's word with the OK on v3)

- Safety rule 1's exception grows a third time: besides listening rows and the input monitor, **the engine** opens interface 5 the same way (IN only) while the Omega is enabled and present, and lets go of it to a listening row's interface lease.
- **A new kind of system change:** `KeyMute` writes `UserKeyMapping` on the receiver's keyboard HID service: only the G-key usages, only that service, never while a G-key is held, cleared on every way out (V3.3). The same kind of write `ConsumerKeyMute` makes on the Envision's receiver. Safety rule 1's source scans name the files where `IOHIDServiceClientSetProperty` is allowed.
- Everything else in "Safety rules" stands: nothing in `Dext/`, `Shared/` or the driver block (O3 stays app-only, driver 25); copy before and compare after every install; **ask the owner before every install** (since 23:01, when an install cut a sitting short).

### V3.7 Questions (a few at a time, when each is needed; you can always just type)

**With the OK on v3:**
- **V3-Q1. Support the PC position first?** In the PC position the Omega works on the Mac only through GDHub (with GDHub's engine off it is not a game pad). — Yes / The PlayStation position first / Both from the start / Something else / Not sure (then: yes).
- **V3-Q6. May GDHub's engine read the Omega's Xbox-protocol interface (only GDHub can then read it: Steam and other programs cannot) and switch off the digits G1–G5 type?** — Yes, and switch a digit off only while GDHub maps that G-key (as the Envision's G2–G4) / Yes, and switch all five off always / Only the reading: the digits still reach the game too / No / Something else / Not sure (then: no, and O3 waits). (Programs that read the keyboard device themselves still see the digits.)
- **V3-Q8. Profile cannot be seen by GDHub on the Omega. What should switch GDHub's profiles on the Omega?** — The game in front only, as today / A G-key used as GDHub's Profile button (you say which; held or pressed) / A paddle or side button once SCUF's app gives it a key (V3-Q4) / Wait for the vendor channel (O10), which may never provide it / Something else / Not sure (then: the game in front only).

**Before the O3 code that needs them:**
- **V3-Q2 (answered 2026-12-07 18:43: one library, but each profile belongs to one controller and a controller shows only its own; see "Answers"). One profile library for both controllers** (v2 question 6)? — One library / Separate libraries / One now, maybe separate later / Something else / Not sure.
- **V3-Q3. Both receivers plugged in: who drives the pad** (v2 question 5)? — The one I last pressed / I plug in one at a time / The Envision always while it is on / The Omega always while it is on / I pick in GDHub / Two players at once (needs a second pad and a driver change; not in this plan) / Something else / Not sure (then: last pressed).
- **V3-Q5. The input monitor while the engine reads the Omega** — It gets a mirror from the engine; the pad keeps working / It pauses the pad while it reads / It leaves the Xbox channel out then / Something else / Not sure (then: mirror).
- v2's **question 10** (Xbox button names in games) is answered (2026-12-07 17:37: PlayStation buttons); its own plan is `docs/plans/ps-pad-identity-plan.md`.

**When you have SCUF's app to hand:** **V3-Q4. Give the paddles and side buttons keys in SCUF's app,** as you did for G1–G5, then a listening row shows what arrives? Choose keys macOS does not act on (not F11, F12, F14, F15). The paddles then stop sending the D-pad to games unless GDHub maps them back. — Yes, I'll try / No, leave them as copies / Something else / Not sure.

**With mockup B:** **V3-Q7. Names in the PC position** — PlayStation names on the drawing, and the Mapping menu says what games receive / PlayStation names everywhere / Xbox names (the PC position's own) / Something else / Not sure (then: PlayStation names on the drawing). The names follow the controller's pad identity (`docs/plans/ps-pad-identity-plan.md` D4): with a PlayStation pad the Mapping menu says ✕ for A and Create for View.

**v2's questions:** 1 is asked inside P3; 2 and 3 are answered by the sittings (the owner moved the switch and used the cable); 8 is V3-Q1; 11 is answered for the PC position by measurement (no HID game pad there, so games cannot see the Omega itself) and asked again only for the PlayStation position; 12 is replaced by V3-Q8; 13's source is answered (15:13: SCUF's pictures) and only "which Omega you have" stays; 16 waits for P6; 18 is answered by the owner's setting (with keys set, G2/G4 send no volume); 7, 9 (now V3-Q7), 14, 15, 17, 19 and 20 stand where v2 put them.

### V3.8 Tests and checks for O3 (replace the decoder line of "Verification per phase", O3 row)

- **XInput decoder:** the neutral packet gives the neutral frame; every bit of the table; stick ends and Y negation; hat from four bits, opposite bits; packets with another type or length refused and counted; no allocation.
- **Readers:** one queue; the key-list callback drops report 2 first; a lease taken with a stick deflected and A held, then G1 pressed → no frame; the lease ended, G1 pressed → neutral sticks until the first new packet; presence leaving active clears the G-key bits; termination, error storms and rematch on the fake backend.
- **KeyMute:** the match always has vendor, product and usage pair; the owner's keyboard and a second Corsair device never written; set and clear wait for release; stop clears; a disabled Omega clears a leftover; the chosen V3-Q6 rule.
- **Lease and mirror:** the interface lease never touches the controller lease or the hold; the run starts its tap only after the engine's answer; every edge reaches the mirror past the cap.
- **CPU:** the engine with the Omega **on and idle in the PC position** (XInput plus report 2) against unplugged, beside v2's check.
- **Omega 12 (latency) for the PC position:** its title drops "250 per second"; t0 is the XInput completion time (a user-space stamp, later than a kernel stamp; said in the report); G-keys timed separately from the key list's HID timestamp; the judge uses each run's measured rate.

### V3.10 O3's build order (2026-12-08, the owner: "Focus only on Omega")

O3 is built in three slices, one implementer at a time, each with the full suite green, committed and pushed; each install asked first. **The owner lifted the P3/P4 install gate (2026-12-08 11:43);** a provisional frozen-packet guard stands in for P3's presence rule ("Answers", 2026-12-08 11:43).
- **O3a, the Omega drives the pad:** `XInputPadDecoder` with its layout guard; the engine's own USB-interface reader (queue-based, IN only); `KeyListReader` with the G-key sources from `signals` into buttons 12–16 (frames only while the Xbox channel is open, live and the Omega drives); the Omega's factory mapping (its Default, V3-Q2); `PadArbiter` ("last pressed", the start rule, the gate, neutral and release on every change, the 2 s re-arm, the stand-down by mapping offer so the driver is never offered an Omega mapping); the read-only interface lease for listening rows (the monitor shows the Xbox channel as held by the engine until O3c); `disabledDevices`; status `devices`; P1's logging. The digits 1–5 still reach games in O3a.
- **O3b, the key silence:** P2's probe row (a system change, on V3-Q6's yes; asked install), then `KeyMute` as V3.3 says, only while GDHub maps that G-key.
- **O3c, the monitor's mirror:** mockup C v2 first, then the engine mirror (V3-Q5's default).
  - **O3c-1, the engine mirror and the page's lights (built 2026-12-08, owner: "I also don't see highlight on screen when I press button on controller"; the monitor's text and mockup C v2 stay for O3c-2).** `EngineCommand.subscribeInput(device:)` / `.unsubscribeInput(device:)` (reads, any peer) and `EngineEvent.inputChanges(device:entries:)` on the link, additive, protocol version 1. An entry is `{control, tNs, down?, x?, y?, value?}` in the description's control ids (`a`, `dpad_up`, `lt`, `left_stick`, `g1`…): buttons, D-pad directions and G-keys (from the key list, whoever drives the pad) and a trigger crossing half are edges, each its own entry with the engine's time, never capped; stick positions and a trigger moving short of half are capped at 100 a second in all and compared with what was last *sent*, so the resting position always arrives; what is held when a client subscribes is its first message. The subscription belongs to the connection (`ConnectionScopedState`), and the pad's hot path costs one nil check (`OmegaPad.mirrorSink`) until a client subscribes. The page subscribes while it is shown and the link is up, turns the entries back into the canonical frame through the factory bindings and lights it with `RemapLighting` and the Envision's own `ZoneLightMark` (moved out of `HotspotView`), in Live view and in Mapping, with no Developer mode. **Installed 2026-12-08 17:22** (asked: "Install now"); backup `~/GDHub-rollback/pre-o3c1-1208-1721`; engine runs = 1 for 30 s, no crash report, the owner's files identical; the app subscribed on opening the Omega's page ("input mirror: omega subscribed (1 now)"). Not yet seen lighting with a press.

### V3.9 Review answers (v3 draft → v3)

| Finding | Severity | Where it went |
|---|---|---|
| Listening rows cannot use the Envision's controller lease (it restores the Envision's controller; listening runs are pinned to hold no lease) | blocker (two reviewers) | V3.3: a new read-only interface lease; the pins amended by name |
| The app's USB backend cannot move into the engine unchanged (main actor, main run loop; the engine runs `dispatchMain()`) | blocker (two reviewers) | V3.3: an engine reader written apart, queue-based; only pure parts shared |
| P1 and P2 need code and a system change before the OK | blocker (three reviewers) | V3.4, V3.5: P1–P2 after the OK, at O3's start; O2 keeps listening-only checks |
| The mapping is left behind by a crash; nothing clears it when disabled | should-fix | V3.3: shutdown sequence, empty-set clear when disabled, the undo |
| Set or clear mid-press can stick a digit | should-fix | V3.3 "never mid-press"; P2's held-key steps |
| Silencing always breaks "if mapped, it means it is mapped" | should-fix | V3-Q6's answers; V3.3 |
| The silence does not reach raw-HID readers | should-fix | V3.3 "What the silence cannot do"; P2; V3-Q6 |
| Profile dropped without asking; the owner's goal | should-fix (two reviewers) | V3.0 says what is not like the Envision; V3-Q8 |
| The G-key setting may differ per onboard profile; "Why" says nothing leans on onboard profiles | should-fix (two reviewers) | V3.1, P5, `signals`-derived sources with factory usages; "Why" amended |
| Two sources (receiver and cable) | should-fix | V3.1: O3 reads 3A2A only; P3 |
| Interface termination, errors, retries in the engine | should-fix (two reviewers) | V3.3 "When the interface goes away" |
| No layout guard for interface 5; other packet types | should-fix (two reviewers) | V3.2 "The layout guard" |
| P2 is not a listening row and has no template | should-fix | V3.5 P2 as a named row with every answer |
| The monitor's mirror changes mockup C; the cap can lose a tap | should-fix (two reviewers) | V3.3: mockup C v2 first; every edge sent |
| Seven questions at once; v2's questions 10, 11, 13 | should-fix | V3.7 grouped by when; 10, 11, 13 placed |
| `ConsumerKeyMute` generalised touches the Envision | should-fix | V3.3: `KeyMute` beside an unchanged `ConsumerKeyMute` |
| Input Monitoring for the keyboard interface | should-fix | V3.3, P1 |
| Three queues; allocation per packet | should-fix (two reviewers) | V3.3 "One queue", the hot path |
| Report 2 at 900/s wakes the engine | should-fix | V3.3 key-list callback; V3.8 CPU |
| "No touch" was not measured | should-fix (two reviewers) | V3.1, P6, V3.4 |
| G2–G4 left on built-in do nothing on the Omega | should-fix (two reviewers) | V3.0 |
| `gKeys` as words duplicates `signals` | should-fix | V3.2: numbers derived from `signals`, pinned by a test |
| The rate "950/s" was the keyboard interface's | should-fix (two reviewers) | V3.0, V3.1 rates corrected |
| A stale XInput packet with a G-key press; a G-key held at power-off | should-fix (two reviewers) | V3.3 key-list frame rule; P3 |
| P4 as written would be blocked by GDHub's own tap | should-fix | V3.5 P4 without `usbInterfaces` |
| v2's owner-facing O3/O4 block, Risks and question 11 are wrong for the PC position | should-fix | V3.0 replaces the block; Risks marked; question 11 placed |
| The decoder's bit table could drift | nit | V3.2 test against `xinputButtons` |
| `HIDReportDescriptor.swift` unguarded by the isolation test | nit | V3.3 joins `EngineIsolationTests.files()` |
| The IN-only scan's token list vs reader code | nit | V3.3 separate files |
| Rollback table says "nothing extra" | nit | V3.3 undo; "Install and undo" |
| Omega 12's latency basis in the PC position | nit | V3.8 |


## Why

- The owner, 2026-12-05: **"I bought Controller Scuf Omega. Layout is similar to Scuf Envision Pro. Most stuff you can copy"**.
- The owner, 2026-11-27: "remember we are building this app for devices which will in different shapes and different buttons. Any register button will have own zone, when label was added and attached to what button zone, will work same way we currently have". The Omega is GDHub's second device, so it is built as data for one device model, not as a copy of the Envision's code.
- The owner, 2026-11-29: "Hardware has defaults and limits, while the app has no limits." And: "use the G1-G5 profile, stating which profile from the app to use, and ignore the profile on the controller itself, which can be set per game in the app." So the app owns profiles on the Omega too. **From v3 on, one exception:** the G-keys rely on the owner's own SCUF-app setting (G1–G5 = keys 1–5, Answers ~20:45), which the controller stores in its onboard profile (V3.1, P5).
- The owner, 2026-11-09, chose that GDHub's driver drives the pad ("Take it over anyway"), knowing the measured gain was small. That stands for the Omega as the direction. This plan only orders the work: the App path first, because it needs no driver update, and the driver path (O9) when the owner says.

"Most stuff you can copy" is true above the receiver and not below it:

| Copied as it is | Copied, with the Omega's own data | New for the Omega |
|---|---|---|
| Zones, labels, leaders, Align, Make even, Edit layout | Layout file, four pictures, lights and hardware descriptions | The receiver's report: a standard Game Pad, report 0x01, 64 bytes, 8-bit sticks, 250 per second |
| Mapping menus, keys and mouse (driver 25's keyboard and mouse) | Which controls exist and what each may send | "Is the controller on?": the receiver may repeat its last report while the controller is off |
| Profiles, front-app switching | Data files (layout, mapping, backups) | macOS's own driver owns the Omega's game-pad interface, so games may see the Omega itself too |
| GDHub's Xbox pad, the translator on the App path | Developer templates (new rows) | The vendor channel (no report IDs): unknown, listened to only |
| Learn | Factory mapping | The driver path: driver 25 knows only the Envision's report |

Today GDHub ignores the Omega. The app matches 3A08/3A09 (`EnvisionProDevice.swift:20`), the engine matches 3A08 on page 0xFF58 with report 6 (`GamepadHIDReader.swift:10–12, 110`), and the driver's tap matches 3A08 interface 3 (project.yml:78–90).

## What changes for the owner

**First GDHub listens (O1, O2).**
- **The left side lists the Omega as a second controller** as soon as its receiver is plugged in. Its row says "Receiver plugged in" until the listening rows show how GDHub can tell that the controller itself is on. Its page has no drawing yet.
- **The Developer picker shows the selected controller's rows.** Select the Omega and the picker lists its own rows, numbered from 1 ("Omega 1. Is the controller linked? (rest, hands, PS)" and on). Select the Envision and it lists the Envision's rows as today. Rows that work on every controller get a group of their own, "Every controller", shown for both. You run the Omega's rows with the Omega in your hands, in two short sittings.
- They only listen. GDHub sends nothing to the Omega or its receiver.
- The Envision's rows 1–24 and your own template ("volume-spike", 25) keep their numbers in the Envision's list.
- A row that asks you to switch the Omega off, or to open the faceplate, asks for your OK again inside the row. You can say no there.
- macOS may ask once to let GDHub read the controller (System Settings). If it does, the row waits for you.
- Nothing else in GDHub changes. While the Omega is selected, menu items that act on the Envision are hidden, not greyed. The Envision works as today.

**Then you play with the Omega (O3, O4).**
- Switch it on. GDHub publishes its game pad, the same Xbox pad games know from the Envision. Games show Xbox button names (A B X Y) for it (a question asks whether that is OK).
- What reaches the pad:
  - both sticks, and L2/R2 as full analogue triggers;
  - the D-pad;
  - ✕ ○ □ △ as A B X Y;
  - L1/R1, L3/R3;
  - Create as View, Options as Menu, PS as Guide.
- The profile follows the game in front, as today. Keys and mouse on buttons work the same.
- What stays Envision-only for now: stepping profiles with the Profile button, Profile + G1–G5, the light colour per profile, and the volume keys per profile.
- Paddles, side buttons and G-keys do what the controller itself makes them do. GDHub can remap them separately only if the listening rows find that they send something of their own.
- On the Omega, G2, G3 and G4 are volume down, mic mute and volume up, fixed inside the controller. GDHub has no way yet to switch that off. So if they become remappable, a remapped G2 would still change the volume. You decide then what GDHub offers.
- The touchpad sends nothing at first.
- The Omega reports every 4 ms in the PlayStation position, against about 1 ms for the Envision. That is the controller's limit. GDHub adds about 0.3–0.4 ms.
- With both receivers plugged in, one controller drives the one pad, by your rule. Changing controller lets go of everything held first.
- Games that read controllers directly will probably see two: the Omega itself and GDHub's pad. A check on this Mac today already shows the Omega listed the way such games look for pads. A row measures what Steam, Shadow and the browser do, and you decide.
- **Until the Omega has its own drawing (O7),** its page shows a live list of what it sends and what reaches the game pad. Its row says "drives the game pad". On the Envision's page a plain line in the status strip says "SCUF Omega is driving the game pad" (mockup A).

**Then the Omega gets its own place in the window (O5–O7).**
- The Omega's page gets its drawing. The menus follow the selected controller (until then, items that act on the Envision are hidden while the Omega is selected).
- The Omega has its own four pictures, zones, labels and mapping. Its first drawing is copied from your Envision layout, and new controls (the touchpad) wait in the zone list for you to drag in.
- Controls GDHub cannot see on the Omega are not drawn at all. Items the Omega cannot use are hidden, not greyed: "Turn off after", "Let GDHub run the controller", Give back, the volume built-ins. Battery is shown only if the listening rows find it in what the Omega already sends.
- The Omega's layout and mapping live in their own folder beside your Envision files. Your Envision layout and mapping are never touched. If you choose one profile library for both controllers, the shared profiles file also holds the Omega's choices.

**Later, only if you ask.**
- The driver path for the Omega (O9, one driver update).
- Its lights, battery and keys handed to the app (O10). Each write is a separate test that you approve.

## What we know (2026-12-05)

**Measured on this Mac** (details in the protocol doc):
- Receiver `1B1C:3A29`, "SCUF OMEGA WIRELESS RECEIVER".
- Interface 0: standard Game Pad (page 1, usage 5), owned by `AppleUserHIDEventDriver` (its personality's raw score is 1; the score on the interface is 1201). Report 0x01, 64 bytes with the ID, 250 per second.
- Interface 1: page 0xFF42, 64 bytes in and out, **no report IDs**, silent.
- Interfaces 2–4: audio.
- No Consumer (volume key) collection anywhere.
- Every idle report was identical, with the motion and timestamp bytes all zero.
- Apple's GameController framework does not list it.
- **SDL-style matching does list it.** `scuf-envision/tools/sdlmatch` (read-only, run today) shows `1b1c:3a29` with 6 axes, 14 buttons and 1 hat, beside GDHub's pad. Double input in SDL games is likely, not just possible.
- **Other programs already hold the receiver open** (read-only registry look, process names only): SteelSeries Engine and CurseForge on the HID side, WindowServer on the event service, and Razer, Chrome and Edge at the USB level. Interface 1 has no report IDs, so anything one program asks there is answered to every opener.

**From other people's work** (not checked on this unit; confidence in brackets):
- The report follows Sony's DualSense layout as licensed pads use it (high; Linux `hid-playstation.c`, SDL `SDL_hidapi_ps5.c`):
  - byte 8: hat, then □ ✕ ○ △;
  - byte 9: L1 R1 L2 R2 Create Options L3 R3;
  - byte 10: PS, touchpad click, then vendor bits (a mute button would be the next bit);
  - bytes 16–27: motion; 28–31: timestamp; touch points at bytes 32 and 36;
  - a battery and charging byte near byte 52 or 53 (low).
- The receiver **repeats its last report byte for byte while the controller is off or asleep**, and bytes 28–31 move while it is live (medium; esp32-procon-bridge, measured on 3A29). So the idle capture was probably taken with no controller linked.
- In the PlayStation position the paddles **arrive as the standard button they are set to**. No own bits for paddles, side buttons or G-keys are documented for 3A29 (medium).
- The PC position shows `1B1C:3A2A` with a 14-byte report, up to 1000 per second (medium).
- `1B1C:3A28` is the only Omega identity in Apple's GameController database on this Mac, and there every paddle, side button and G-key is its own button (high, read locally). Which connection gives 3A28 is unknown, probably the cable.
- Steam and SDL may treat the Omega as a PS5 pad. They would then read its feature reports and write its output report 0x02 (lights, effects). That is other software writing to the Omega, not GDHub (low to medium; the shape of feature report 0x03 matches what SDL looks for).
- The product (high; SCUF manual):
  - 4 paddles P1–P4 (inner pair removable), 2 side buttons S1/S2, G1–G5;
  - a Profile button with 3 onboard profiles;
  - in PlayStation mode G2 is volume down, G3 mic mute, G4 volume up, fixed on the controller;
  - no rumble;
  - under the faceplate, a wired/wireless/Bluetooth switch and a PlayStation/PC switch.

**The one finding that decides the most:** whether paddles, side buttons and G-keys set a bit of their own in a position GDHub can read. If they do not, GDHub cannot tell a paddle from the button it is set to. "Omega 2. Every control, one by one (listen only)" and "Omega 3. Paddles and side buttons in each of the controller's own profiles" answer it. O2 ends with a gate on it.

## Design

### 1. One device model; a device is data

A **device description** says everything specific to a device. Features read the description and never a device id (the owner's multi-device rule).

| Section | Holds | Read by |
|---|---|---|
| `id`, `displayName` | "envision-pro" / "SCUF Envision Pro"; "omega" / "SCUF Omega" | sidebar, logs, file paths |
| `identities` | VID/PID with a role (`linked`, `idle`, `pcMode`, `cable`), each naming its input format, the **SHA-256 of its report descriptor** and the bcdDevice seen | match lists, engine readers, status |
| `input` | interface (usage page, usage), report ID and length, `reportIntervalUs`, the field table onto the canonical frame (§2), the presence rule (§3), an optional `status` field (battery, charging) | app and engine decoders; Developer judges; later the driver (§9) |
| `controls` | remappable ids in order, stick ids, built-in ids, echo keys and their identity bits, default outputs, volume keys, Profile button and jump keys, symbol-only labels, the power button's name, the words for each control | mapping, learn, encoder, router, menus, profiles, templates |
| `capabilities` | `pad`, `driverTap`, `softwareMode`, `frameEdges`, `consumerVolume`, `controlChannel`, `echo`, `battery` | engine wiring; menus (hidden when off) |
| `resources` | bundled layout, lights and hardware file names | loaders |
| `files` | every data-folder path of the device (§5) | stores |

- **The Envision's description is compiled in** and reproduces today's constants exactly, so the engine never depends on decoding a file to drive the Envision. A test round-trips it through the JSON form, and another pins its control lists to today's statics, element for element.
- **A new device is a bundled JSON file**: `Sources/GDHub/Resources/omega-device.json`. A description that fails validation means that device is not read (logged once). The Envision is unaffected.
- **The layout guard.** At match time the reader and the app compare the live report descriptor's hash with the identity's `descriptorSHA256`. The descriptor is read as a registry property; nothing is asked of the device. On a mismatch (a firmware update, the Mecha variant, another receiver revision) the device is not decoded, the status says "unknown layout" (Developer line), and it is logged once. A test covers a changed descriptor.
- **One registry** (`DeviceRegistry.all`) builds the app's match list, the sidebar and the engine's readers. A test checks they agree.
- `DeviceModule` (`Devices/DeviceModule.swift`) stays the routing seam. Today's `EnvisionProDevice` becomes its one controller implementation, `ControllerDevice(description:)`, in O5.
- **What a third controller needs:** `<id>-device.json`, four pictures, `<id>-layout.json` (or an empty layout that Learn fills into the zone list, the owner's flow), and optionally lights and hardware files. Its listening rows are data too (§8).
- **When code is needed:** only if the device breaks the canonical frame's limits (4 stick axes, 2 triggers, 1 hat, 19 buttons, 13 extra bits) or speaks a new control-channel transport.
- **When a driver build is needed:** only for the Driver path.

The description arrives in two steps, so the owner plays early:
- **O3** adds the parts the engine needs: identities, input, presence, capabilities, and the factory bindings.
- **O5** adds the rest: files, control lists, resources, and the rename.

### 2. The canonical frame: one translation at the edge

`GamepadFrame` (`EnvisionProReport.swift:5`) becomes GDHub's frame for every controller. Its byte form stays the Envision's 16-byte report 0x06.

- The engine already turns a frame back into that report for the shared C translator (`XlateCore.swift:62–66`).
- So the C core, GDHM v1, `PassthroughPadMapper`, learn's thresholds (4000 / 8000 / 14000 and 80, `LearnSession.swift:36–57`), the drawing and every pin run unchanged.
- **Nothing goes into `Shared/`**, so the build guard keeps accepting `--same-build`.

Each device's report is placed by role, not by raw bit:

| Canonical place | Role | Envision (report 0x06, as today) | Omega (report 0x01; provisional until Omega 2) |
|---|---|---|---|
| `x`, `y` / `z`, `rz` | left / right stick, int16, centre 0, right and down positive | int16 fields | bytes 1–4, u8: `round((v − 128) × 32767 / 127)` clamped to ±32767 (0x80 → 0, 255 → 32767) |
| `lt`, `rt` | 0…1023 | 10-bit fields | bytes 5, 6: `(v << 2) \| (v >> 6)` (255 → 1023) |
| `hat` | 0 N … 7 NW, 8 none | 4-bit field | byte 8 low nibble; 8–15 → 8 |
| buttons 1–4 | south, east, west, north | A B X Y | ✕ (8.5), ○ (8.6), □ (8.4), △ (8.7) |
| buttons 5–6, 7–8, 9–10, 11 | bumpers; view and menu; stick clicks; home | LB RB, View Menu, L3 R3, Start | L1 R1 (9.0, 9.1), Create Options (9.4, 9.5), L3 R3 (9.6, 9.7), PS (10.0) |
| buttons 12–16, 17 | G1–G5, Profile | as today | only if Omega 2 finds their bits |
| buttons 18–19 | the device's own | unused | touchpad click (10.1) → 18 |
| extra bits 0–5 | identity of the echo keys, in the device's echo-key order | paddles, SAX | only if Omega 2/3 find the paddles' and side buttons' own bits |
| extra bit 6 | software-mode flag (`EnvisionProReport.swift:26`) | byte 15 bit 0x02 | **never written**; a table that targets it fails validation unless `capabilities.softwareMode` |
| extra bits 7–12 | the device's own | unused | spare |

The Omega's digital L2/R2 bits (9.2, 9.3), byte 7 and bytes 12–63 are not in the frame. A still controller therefore gives equal frames, and the sink's drop of equal frames (`VirtualPadSink.swift:568`) keeps working.

Why roles and not raw bits:
- The Omega's standard controls land where the Envision's do. **In O3 the Omega's factory bindings are `ControlMapping.default` as a whole** (`ControlMapping.swift:209–235`). The extras stay bound to canonical places the Omega's table never sets, so they never fire. A test pins the equality.
- This also keeps the in-process C translator. The sink builds it through `MapBlobEncoder.encode` (`VirtualPadSink.swift:618–629`), whose loops run over the Envision's control lists (`MapBlobEncoder.swift:107–112, 183–190`). With the default bindings the blob is the one it already knows. A test asserts the sink reports the C core, not the Swift fallback, for the Omega's mapping.
- The echo filter, the encoder, the Developer overlays and learn text assume A…R3 in buttons 1–10. They keep working with no change.
- Each Omega identity (PlayStation, PC, cable) can map onto the same places, so one mapping survives a flip of the switch.
- `VirtualPadSink.submit` reads the software-mode bit of every frame (line 566). With extra bit 6 never set by the Omega, the sink needs no change there.

Where the knowledge lives:
1. **The description's `input` table is the one source**: fields `{target, byte, bit, width, type}`, plus the report ID, length and interval.
2. **`DescribedReportDecoder`** (new, `Sources/GDHub/Devices/Input/`, engine-safe) compiles the table into fixed arrays at load. On the hot path it allocates nothing and logs nothing. It refuses any report whose ID or length differs. It is added to `EngineIsolationTests.files()` by name, because only `Engine/` and `Output/VirtualPad/` are scanned as whole folders (lines 23–43).
3. **The Envision's input is `"format": "canonical-0x06"`**: today's `GamepadFrame.parse`, the same code, with no table on its hot path.
4. The Swift decoder is later the oracle for the driver (§9).

### 3. Is the controller there? (set from Omega 4, never guessed)

Today: the first report means active, and 2 s without one means asleep (`ControllerPresence.swift:7`; the app's copy is `EnvisionProDevice.swift:31`).

If the Omega's receiver repeats its last report while the controller is off, that rule never fires. Worse, **a button held when the controller went off stays held for ever**, because the repeated report still carries it.

The description's presence rule takes one of these forms:

| What Omega 1 and 4 show | Rule |
|---|---|
| Reports stop when the controller is off, and keep coming while it is on and still | `reportsStop`: today's rule |
| The product id changes (as 3A08 → 3A09) | `idleIdentity`: that id is "receiver idle" |
| Reports repeat when off, and some bytes move on every live report even when the controller lies still (expected: 28–31) | `liveBytes`: active only while those bytes changed within a window. When they stop, the device is asleep, the pad goes neutral and no frame is submitted, even though the report still shows the button. Window from the recording; starting value 500 ms |
| Reports come **only on change** while the controller is on and still | `changeOnly`: no asleep timer while the interface is present. Today's 2 s timer would let go of a button held steady for more than 2 s. Asleep only on an identity change or on what Omega 4 shows for the controller's own sleep |
| None of these tells | O3 does not install. The owner chooses with the data in front of them: (a) a read-only GET of one feature report, with consent, moved forward from O10; (b) play only in the position or on the cable where one of the rules does tell; (c) accept the stuck-button risk with a time limit the owner picks (a held button is let go after N seconds without any change); (d) stop the Omega work here; (e) Something else; (f) Not sure (then: stop and talk) |

The reader computes the live-bytes check with one small compare per report, outside the canonical frame. While the device is asleep the reader does nothing else per report (no decode, no statistics), so a receiver that repeats 250 reports a second for ever costs almost nothing. O3 measures the engine's CPU over 60 s with the Omega off against unplugged.

After the Mac wakes, every device's presence starts asleep until real (or live) reports arrive.

### 4. The engine: one reader per device, one game pad (O3)

**`GamepadHIDReader(description:)`**: one class, one instance per pad-capable device, all on `vhidQueue`.
- Matching comes from the description. Omega: VID 0x1B1C, PID 0x3A29, PrimaryUsagePage 1, PrimaryUsage 5. The open is non-exclusive, as today (line 76).
- The decoder is chosen once at start, per device, never per report ID.
- Each reader has its own `ControllerPresence`, `framesSeen` and `CallbackStat`. The meter timer (`EngineService.swift:334–339`) collects and logs one line per reader.
- **Two checks before it goes into the engine** (the lesson of the 2026-11-30 crash loop):
  1. The open-and-read pattern for 3A29 is proven in a standalone receive-only program.
  2. A Terminal-run tool does not prove what the LaunchAgent may do, so the engine logs `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` and the open result once at reader start. If access is denied, the reader stays closed, the Envision is unaffected, and the plan stops for the owner (a System Settings approval).
- **An off switch that needs no reinstall:** the defaults key `disabledDevices` (for example `["omega"]`), read at engine start, skips that device's reader. A test shows the Envision's wiring is identical with it set. It is documented in HANDOFF beside `inputPath`.

**Envision-only parts are armed by capability, and never see an Omega frame, interface or count:**
- `ProfileReleaseEdge`, `LiveWatch`, `FrameRing`;
- `tapSupervisor.engineFrames` and `presence.onInterface → tapSupervisor.controllerInterface(up:)` (`EngineService.swift:104, 187`). If Omega frames fed these, the supervisor would raise "tap absent" (F2, `TapSupervisor.swift:606`) and stall fallbacks. Three fallbacks in 10 minutes latch the **limiter** (lines 174–175; the breaker, lines 176–177, counts driver restarts within 120 s; both are stored under `tapBreakerTrippedAt`) and switch off the Envision's driver path;
- `EngineControllerHost`, the takeover and the hold;
- `InterfaceFourReader` and `ConsumerKeyMute`. They match 3A08 in code today. That stays through O4; in O5 their matching comes from the identities of the device whose description has `controlChannel` and `consumerVolume`.
- `ControllerFrameEdges` keeps stepping on the Envision's frames whoever drives, because it tracks the Envision's own state (software mode, for the hold). Its switching outputs (`profileNext`, `profileJump`, `mute`, `EngineService.swift:237–246`) are acted on only while the Envision drives.

**`PadArbiter`** (new, pure, tested; on `vhidQueue`) decides which device drives the one pad.
- Inputs: each device's presence, and "something was pressed or moved". Activity is a button, hat or extra-bit change, a trigger change over 80, or a stick change over 4000: learn's own numbers.
- The rule is the owner's (asked after O2). Default: the controller last pressed drives.
- **Start rule:** at engine start, and whenever exactly one device is active, that device drives without a press. With none active, nobody drives and the pad is told "not active".
- **Everything that acts on the shared pad goes through the arbiter, for the driving device only.** Today `presence.onChange` (`EngineService.swift:211–216`) calls `router.reset()`, `poster.releaseAll(.controllerGone)` and `core.controllerStatus(status)` for the one presence. In O3 those three move behind the arbiter. Otherwise an Envision going to sleep while the Omega drives would let go of the Omega's held keys and send a neutral in the middle of play (`EngineCore.swift:239–244`).
- The Envision's own wiring stays on the Envision's presence: `tapSupervisor.controllerActive()` and `controllerHost.presenceChanged`.
- Sleep and wake reach every device's presence and the arbiter. Today `PowerObserver.didWake` wakes the one presence only (`EngineService.swift:309–312`).
- **The gate.** In the reader's hot path `router.step(padFrame)` (keys and mouse) runs before `core.sink.submit` (`GamepadHIDReader.swift:128–129`). Both, and the acting-on of frame edges, sit behind the same one-bool "this reader drives" check. A non-driving controller therefore fires no key, no mouse button and no pointer move.
- On every change of driver, in this order:
  1. `router.reset()` and `poster.releaseAll(.controllerGone)`: nothing stays held.
  2. The pad goes neutral. When the engine posts, that is the sink's own neutral. While the driver is LIVE, `sink.neutral(force: false)` returns early (`VirtualPadSink.swift:763–765`), so the neutral is the driver's own, inside `setForwarding(INERT)` at step 5, where the gate also opens through `onDrive(false)`.
  3. The echo state is reset **explicitly**. The sink resets it only when the echo parameters differ (`VirtualPadSink.swift:557–560`), and under one profile library they can be equal.
  4. `core.setMapping(the new driver's composed mapping)` and `router.setMapping`; then `core.controllerStatus(the driving device's status)`, so auto-publish and neutral-on-sleep follow whichever controller drives.
  5. `tapSupervisor.invalidateMapping()`.
- A device with `echo` off composes a mapping with no echo parameters (a test).

**The driver stands down while the Omega drives, through a path that already exists.**
- `tapSupervisor.mappingOffer` (`EngineService.swift:197–203`) answers `.unsupported("the SCUF Omega drives the game pad; it has no driver path")` whenever the driving device has `driverTap` off. The check wraps the closure, so remap-step2 S6's change of its signature (`(revision, maxVersion)`) composes with it.
- The supervisor already treats that answer as "stand down: INERT, the engine posts. Not a fault: no fallback, no limiter entry" (`standDown`, `TapSupervisor.swift:809–817`).
- It already comes back by itself when a later offer can be encoded (`invalidateMapping`, 440–462).
- So no new supervisor state is needed, and **the driver is never offered an Omega mapping**. A test pins both.
- **No churn.** Under "last pressed", quick switching would arm and disarm the driver path each time (a self-test and an open of interface 3 per arm). So the offer stays `.unsupported` until the Envision has driven for 2 s without a break (the SHADOW minimum), and then one `invalidateMapping` arms it. A supervisor test makes 50 quick switches: no fallback, no limiter entry, a bounded number of `setForwarding` calls.
- To be proven by tests, not assumed:
  - stand-down from LIVE gives `onDrive(false)`, and the pad is neutral through the INERT switch before the first Omega frame (the Envision holding a button on LIVE, then the Omega pressed);
  - the Envision re-arms through SHADOW when it drives again;
  - with only the Envision registered (or `disabledDevices` set), the arbiter never stands down and the offer is byte-identical to today's;
  - at engine start, an orphaned pinned LIVE pad is adopted correctly while the Omega is the driving device.

**The mapping each device drives.**
- `EngineProfiles` (one, as today) gains `composed(bindings:)`: the active profile's outputs over another device's bindings, through the existing `ProfileComposer`.
- `applyMapping()` (`EngineService.swift:325–329`) recomposes for the driving device.
- In O3 the Omega's bindings come from its description, so **the engine reads and writes no Omega file**.
- **(v3, V3-Q2)** Profiles are per controller: the Omega runs its factory mapping (its Default) until it has profiles of its own (O7); the Envision's profiles never act on it.
- The hold's composition (`composed(holdEngaged:)`) is used for the Envision only.

**Developer runs pin the driver.** While a Developer run is active, the arbiter is pinned to the template's device, by a lease over the engine link (the same way a run already takes the path). A touch of the other controller is then ignored and counted. The run report records `drivingDevice` and every change in `pathEvents`. The pin ends with the run, on Stop, and when the app's connection goes. "Omega 11. With the Envision: which one drives the pad" is the one row that runs unpinned.

**Status.** `EngineControllerStatus` gains, additively, `devices: [{id, status, driving, layoutKnown}]`. The status strip (everyday) says which controller drives the pad when it is not the one shown; the Driver menu (Developer only) shows "Game pad driven by: SCUF Omega (App)". New engine files join `EngineIsolationTests`' lists.

**In-app mode** (no engine agent; not the owner's set-up) keeps today's behaviour until O7, where `AppModel` uses the same arbiter.

**New saved settings** (so the RSUGD rename plan carries them over from the old defaults domain): `disabledDevices`, the sidebar's `selectedDevice` (O7), and `padDriverRule` only if the owner picks a rule that needs saving.

### 5. Files per device (O5, before any Omega file can be saved)

Today the names are fixed:
- `ControlLayout.userLayoutURL`, `preEditSnapshotURL`, `backupsDirectory` and "layout before zones.json" (`ControlLayout.swift:271–300`);
- the bundled resource "envision-pro-layout", always merged with the Envision's lights;
- `MappingStore.envisionPro` (`MappingStore.swift:8`);
- the profiles name through `HardwareDescription.files.profiles` and its fallback `defaultProfilesFileName` (`HardwareDescription.swift:58–61, 82–85`), used by `ProfilesStore(besides:hardware: = .bundled)` (`ProfilesStore.swift:22–23`) and `EngineProfiles(… profiles: .envisionPro)` (`EngineProfiles.swift:55`);
- `state/profiles-state.json` (`Profiles.swift:435`), `state/profiles-testset.json` (`TestProfileSet.swift:42`);
- `state/controller-hold*.json` (`ControllerHoldTypes.swift:107–108`);
- `dev-runs/.controller-inflight`, which carries no device id (`ControllerInflight.swift:52`).

With two devices on these, one device's `recoverInterruptedEditIfNeeded` (`EnvisionProDevice.swift:666–674`) would "recover" the other's pre-edit snapshot into its own layout. That is the 2026-11-10 incident.

`DeviceFiles` (new) is **the one source of every path a device owns**:

| | Envision (unchanged, byte for byte) | Any other device, e.g. `omega` |
|---|---|---|
| layout, pre-edit snapshot, layout backups | `envision-pro-layout.json`, `envision-pro-layout.before-edit.json`, `layout-backups/` | `devices/omega/layout.json`, `layout.before-edit.json`, `layout-backups/` |
| mapping, backups | `envision-pro-mapping.json`, `mapping-backups/` | `devices/omega/mapping.json`, `mapping-backups/` |
| profiles, backups, state | `envision-pro-profiles.json`, `profile-backups/`, `state/profiles-state.json` | one library: the Envision's files; separate: under `devices/omega/` |
| hold, in-flight | `state/controller-hold*.json`, `dev-runs/.controller-inflight` | under `devices/omega/state/` |
| shared by all | `dev-runs/` reports, `dev-scripts/`, the engine's own status files | the same |

- **`HardwareDescription.files` is retired as a source.** The Envision's value stays in its JSON, and a test pins it equal to `DeviceFiles`' literal. The silent fallback to "envision-pro-profiles.json" goes: a description without `files` has no profiles name. The default arguments `hardware: .bundled` and `profiles: .envisionPro` are removed, so each caller passes its own device's. Without this, a separate Omega library built beside `devices/omega/mapping.json` would be named `devices/omega/envision-pro-profiles.json`.
- The backup folders are already derived from each file's own folder (`MappingStore.swift:86`, `ProfilesStore.swift:30`, `ControlLayout.swift:295`), and the profiles state from the mapping file's folder (`EnvisionProDevice.swift:273`). A folder per device separates them with little code.
- `ControlLayout`'s statics become a per-device store: load, save, snapshot, backups, restore list, bundled resource, lights. The static forms stay as Envision wrappers, so the pins and tests keep compiling.
- `MappingStore` gets a per-store factory mapping. Today a missing or unreadable file gives the Envision's `.default`.
- The in-flight file gains `deviceID` (missing = envision-pro, so an older build still reads it). The takeover refuses to adopt or restore a file of another device.
- With one profile library there is **one library object and one writer**, shared by both devices' screens. **(v3, V3-Q2)** Each profile carries the id of the controller it was created for (a missing id = the Envision, so an older build still reads it); a controller's screens, menus, front-app switching and the engine see only that controller's profiles. It normalises outputs against that controller's control set, so an Omega-only output (the touchpad) is not dropped by `Profile.normalised`.
- Every new path joins `RealSupportFolderTests`. A new test pins the Envision names as literal strings and checks that no path is shared between devices, apart from the shared ones above.

**No sender exists for a device without a control channel.** Only `ControllerTakeover` checks `hardware.targets` (line 489). The control's background traffic does not: the battery, sleep and profile reads on "active" and every 60 s (`EnvisionProControl.swift:337–343, 381–395`) use the Envision's fixed target and report ID 2. So for a device whose `capabilities.controlChannel` is off:
- no `EnvisionProControl`, `ControlInterfaceLink`, `EngineControllerHost` or `InterfaceFourReader` is built, and no send closure exists;
- `HIDMonitor.sendOutputReport` refuses a device whose description has no control channel;
- a test shows the set of send sinks is empty with the Omega's description.

### 6. Controls, ids and labels (O5; the extras' tables in O8)

- **Ids are reused by role**, labels come from the layout:
  - `a` = Cross, `b` = Circle, `x` = Square, `y` = Triangle;
  - `lb`/`rb` = L1/R1, `lt`/`rt` = L2/R2, `l3`, `r3`;
  - `view` = Create, `menu` = Options, `start` = PS;
  - `dpad_*`, `left_stick`, `right_stick`;
  - `g1`–`g5`, `profile`, the four `paddle_*`, `sax_left`/`sax_right` = the side buttons.
- This keeps `defaultOutput`, the Developer overlays and a shared profile library working.
- **New id:** `touchpad`, and whatever else Omega 2 finds.
- `ControlMapping` gains `controls` (not encoded; default the Envision's). The statics stay as Envision aliases, so `GDHMv1PinTests` and `MappingPinTests` stay byte-identical.
- The decoder takes the set from `decoder.userInfo`. Today it drops any output whose id is not in the static lists (`ControlMapping.swift:619–625`), which would silently lose a touchpad remap at the next read.

**Every hard-coded Envision table, and what happens to it:**

| Table (where) | What happens |
|---|---|
| `ControlMapping.remappableIDs`, `stickIDs`, `builtInIDs`, `echoKeyIDs`, the identity table, `defaultOutput` (352–433) | Move into `controls` (O5) |
| `ProfilesEditing.volumeKeyIDs` (:187), `RemapLabel.isSymbolOnlyKey` (:54), `ProfileChipModel`'s jump count, `OutputRouter`'s control list (:58–62), `LearnSession`'s identity test, `DevModel`'s validation | Move into `controls` (O5) |
| `RemapMenuModel` built-in titles and notes (:133–142) | Move into `controls` (O5). They say G3 = "Volume up" and G4 = "Mute"; the Omega's G3 is mic mute and G4 volume up |
| `MapBlobEncoder` `buttonControls`, `stickControls`, its label table, its loops over the id lists (:107–112, 183–190, 216–223) | Read `controls` (O5). `touchpad` and any O8 id must be handled there, or the sink silently falls back to the Swift mapper; the parity test asserts the C core |
| `MappingStore` echo-key backup trigger (:105), `ProfileReleaseEdge` (:39), `DevRunCore` (:204, :1719), `DevExpectation` identity use | Read `controls` (O5) |
| `DevRecorder.keyBits` (:12–15), `DevJudge.keyLabel` (:940–942), `EchoParams.factoryItems` (`EchoFilter.swift:23`) | Stay Envision-by-capability through O7: they are used only for a device with `echo` on, which the Omega is not. They move into `controls` in O8 if the extras get identity bits. Until then no verdict can name an Omega side button "SAX left" |
| `ControllerHoldTypes.tableKeys` (:79), `ConsumerKeyMute.usageByControl` (:58) | Stay with the Envision: both act only on a device with `softwareMode` / `consumerVolume`. They move into the hardware description in O10 if the Omega gets a hold |
| `scripts/tools/controller-tests.py` (`b[0] != 0x06`, :234), `echo-survey.py` | Refuse a report whose header `device` is not envision-pro, with a test (O1) |

### 7. The window (the list in O1; the Omega's page grows in O3; its drawing in O7 after mockup B)

The owner, on mockup A v1 (2026-12-05 12:46): "Isn't should second controller". So the Omega is listed from O1, not O7.

- **Sidebar (O1):** `List(selection:)` over the registered devices, replacing the single hard-wired row (`App.swift:369–377`). Every registered controller is listed, plugged in or not, as the Envision is today. The selection is saved. Each row shows the status dot and, from O3, "drives the game pad" under the controller that does.
- **Which devices are listed (O1):** from the registry. O1 adds description step 0 for the Omega: `id`, `displayName` and `identities` only, enough to list it without decoding anything. In O1–O2 its row's status comes from a registry-only watch of its identities (nothing is opened): "Receiver plugged in" or "Disconnected". "Connected" and "Asleep" need the presence rule, so they come from the engine's `devices` status in O3.
- **The Omega's page before O7:** no drawing. The status strip (battery hidden unless a source exists), the Developer button when GDHub ▸ Developer is on (its listening rows run here, with the step's words where a drawing would be), and from O3 a live list of what it sends and what reaches the pad, in the spirit of `InputMonitorView`. While it is selected, items that act on the Envision (Edit layout, Mapping, Learn, the Layout menu, the Controller menu's battery and sleep lines) are hidden, not greyed. The page is generic: any registered device without a layout gets it.
- **Menus (O7):** Undo, Developer, Driver and Layout follow the selected device. They are bound to `model.envision` today (`App.swift:337–350`). The Controller menu is bound to `model.controllerStatus` (`App.swift:346`), one model built with the Envision's lights (`App.swift:72`); it becomes per device too. The Restore list (`App.swift:457`) shows the selected device's backups only.
- **Status per device:** a device without a control channel gets a "none" status model. "Turn off after ▸", "Let GDHub run the controller" and Give back are hidden. Battery is hidden unless the description has a battery source (`input.status`, found by the listening rows, or the control channel in O10). Today `ControllerCommands` shows "Battery: unknown" when there is no reading (`App.swift:509`).
- **`HIDMonitor` fixes, landing in O5 before 3A29 enters its match list:**
  - `controlDevice(productId:)` never falls back. Today `refreshControlLink` (`App.swift:268`) uses the form that falls back to **any** 0xFF42 interface (`HIDMonitor.swift:128–134`). In in-app mode, with the Envision unplugged as it is now, the Envision's Bragi frames would then go to the Omega's interface 1;
  - the Bragi reply fast path and `shouldDrop` (lines 63–67, 183–190) apply only to interfaces whose device says report IDs;
  - synchronous reports are routed by device through `routes`. Today every synchronous report goes to `envision` (`App.swift:92–95`).
- **The Omega's first drawing is copied, not hand-written.** A one-off script reads a **read-only copy of the owner's current layout** (31 controls, 18 follow links, front label space 0.24 / 0.24). The committed fixture `owner-layout-follows-2026-11-28.json` is the fallback; it carries the accidental front right space of 0.8455, which the script resets to 0.24. The script never touches the data folder. It:
  - keeps ids, kinds, order, views, positions, zones, follow links, mirror lines, gutters and columns;
  - **drops the `lights` array** (the owner's file has six; with an empty Omega lights description they would stay as undescribed lights);
  - swaps labels by the owner's choice and points the images at the Omega pictures;
  - sets the device name and usb 0x1b1c/0x3a29, with no serial;
  - drops controls the Omega lacks, **and controls GDHub cannot see on it** (hidden, not greyed: a zone with no Mapping menu would read as greyed);
  - adds `touchpad` with `placed: false`, so it waits in the zone list strip (`ControlLayout.swift:108–116`).
  A script test covers the gutter reset and the dropped lights.
- **Pictures:** four Omega images in the Envision's frames (670×480 front and back, 320×480 sides), sources kept in `docs/layout/sources/`. The positions are fractions of the Envision's pictures, so they fit only if the Omega is cropped the same way. Otherwise the owner moves zones in Edit layout.
- **Resources:** `omega-layout.json`; `omega-lights.json` (empty); `omega-hardware.json` with no targets, mode, heartbeat, lighting, key table or `files`. By §5 no sender is built for it at all.
- **Mockup B** (`docs/mockups/omega-devices.html`), drawn from the owner's real layout, checked with its longest real content, stored in `docs/mockups/` and attached as HTML, approved before any O7 code:
  1. the sidebar with both controllers and who drives the pad;
  2. which menus follow the selection;
  3. the Omega drawing in all four views with the chosen labels, the touchpad in the zone list, and no zone for a control GDHub cannot see;
  4. a Mapping menu on an Omega control (Controller ▸ names by the owner's choice; no volume built-ins; how G2–G4's fixed volume is said);
  5. the status strip and Controller menu with the hidden items;
  6. the profile chip, and Profiles mode with the Omega selected and a shared library (it says on screen that a remap of A also changes Cross).

  It says how a third device, or a newly learned button, gets each feature. **Mockup B is updated and approved again before any visible change in O8, O9 or O10.**

### 8. Developer mode for a device GDHub cannot decode yet (O1)

Today, with only the Omega plugged in, every step except ask and power waits for ever:
- `DevSession` holds `weak var device: EnvisionProDevice?` (:153) and gets frames only through `frameTap` (:643);
- `GamepadFrame.parse` accepts only 16 bytes with ID 6;
- the ready gate (`readyGate`, `DevRunCore.swift:1201–1210`) waits for the Envision to be active, for its frames, for the virtual pad and for the path;
- the `power` step ends on `controllerActive` (`DevRunCore.swift:1146–1153, 2058–2066`), which comes from the Envision's status and would never turn off for a receiver that repeats its last report.

O1 adds a **generic listening tool**. No product id and no device name is in its code (the owner's multi-device rule).

- **A raw template says what to listen to, in its own `match` block:** vendor id, a list of product ids, and usage pages. The Omega rows list 3A29 (measured), 3A2A (PC position, from other people's work) and 3A28 (Apple's database). A third device's listening rows are new template data, with no code.
- **`DevRawTap`** (new, `Sources/GDHub/Developer/`): its own IOHIDManager on the template's `match` list.
  - It opens non-exclusively and reads every HID interface of the matched products.
  - It opens **only the listed products**. A match on the vendor alone would also open other Corsair devices (a keyboard would mean reading keys).
  - It runs **only while a raw template runs**. It is separate from `HIDMonitor`, so nothing in the app's normal path changes in O1.
  - It uses the timestamp callback, so `tK` is on the same clock as the existing latency rows.
  - Report sizes come from the descriptor and the max-report-size properties, never from reading an element.
- **A USB-level watcher** beside it: `IOServiceAddMatchingNotification` on `IOUSBHostDevice` for the template's vendor id. It reads registry properties only and never opens anything. It records every arrival and departure while a raw template runs: product id, product string, bcdDevice, and each interface's class, subclass and protocol. So "nothing appears" in the PC or cable row can be told apart from "a device the Mac does not drive as HID".
- **The run header** gets a device block: VID, PID, product string, bcdDevice, usage pairs, the descriptor's SHA-256, the source table once one exists, and **the other programs that hold each interface open** (process names from the registry's `IOUserClientCreator`). The block is left out for Envision runs, so `testSampleReportBytesArePinned` (`DevRunReportTests:42`) keeps its bytes.
- **Never the serial, never a write.** The tap and the watcher never read a serial number, and they contain none of the calls of safety rule 1. Source-scan tests pin both, the way `EngineIsolationTests` pins the engine. A test fails on any serial-like key in reports and fixtures.
- **Template field `device`** (optional; nil = envision-pro and left out of the file, so rows 1–24 keep their bytes and rows 1–12 their SHA-256 pins; `"any"` = every controller). `DevTemplates.load` validates a template against its device's descriptions, or against none for the raw rows, which name controls in words.
- **The picker per controller** (the owner, on mockup A v1, 12:48: "This split into generic which will be visible to all devices, and spesific to device which will be visible. Otherwise this lis is getting clunky"):
  - the picker shows only the rows of the controller selected in the sidebar, then the group "Every controller" (`device: "any"`), then that controller's local rows. **Developer mode has no controller switch of its own** (the owner, 12:56: "If the current window is active, why do I see both in Developer? it will confuse"): the sidebar is the one place to choose, and the Developer bar never names or lists the other controller;
  - numbers run down the list as drawn, so each controller's list starts at 1. The Envision's rows 1–24 and the owner's local row 25 keep their numbers while "Every controller" is empty;
  - a row moves to "Every controller" only after it has passed on every registered controller. In O1 the group is empty, so it is hidden. A move renumbers the rows after it in the Envision's list; HANDOFF records the old and new numbers when that happens;
  - a group with no row the selected controller can run now is hidden, not greyed (the Omega's generic rows appear in O3, when GDHub can decode it);
  - in chat a row is named with its controller, number and title: "Omega 2. Every control, one by one (listen only)", "Envision 9. Latency: controller to pad, per press (App, then Driver) — T8 gate";
  - a Developer run follows the selected controller; a local template with no `device` is the Envision's.
- **Gates for raw rows.** No raw row uses the `power` kind or any gate built on `controllerActive`.
  - Ordinary raw step: "a listed identity is present and its reports arrived within 250 ms".
  - Identity-change steps (off, on, the switch, the cable, the receiver unplugged): the gate is "any listed identity present, or none". The step is a timed question with one answer per outcome, with the recording running throughout.
  - No pad check and no path check. **A raw row never calls `DevInputPathControl`** (the input path is the one thing a Developer run changes); its path is recorded as `none`.
- **A raw record step:**
  - the window opens on any change outside a noise mask learned in an earlier hands-still step;
  - the hat, the button bits and the vendor bits count as presses; sticks, triggers, byte 7 and bytes 12–63 count as analogue or noise;
  - press changes are kept as they came: `{n, t, src, id, hex}`;
  - if motion or timestamp bytes move on every report, "change-only" would keep all 250 a second. So for analogue and noise bytes only every Nth report is kept, under the existing cap of 4000 per step (`DevRecorder.swift:7`);
  - raw reports are stored under a new key, `deviceReports`, not `receiver` (which means 16-byte report 0x06 to the existing readers);
  - **every byte from 7 to 63 is summarised** (changes, min and max, first and last values, the first and last 50 reports whole), so the motion and timestamp format can be read and a battery or charging byte is not missed;
  - "no press shown in 10 s" is a finding, not a failure.
- **Reader:** `scripts/tools/raw-survey.py <run.json>` (generic; it reads the descriptor from the run header) prints, per step:
  - which byte and bit went on and off, named from the descriptor (X, Hat, Button 2, vendor 0x21 bit 5…);
  - analogue ranges, the rate and gaps;
  - which bytes moved while still (the live bytes);
  - other interfaces' reports, identity changes and USB arrivals.
- **Redaction and tools:** `scripts/tools/session2md.py` also redacts USB serial strings. `scuf-envision/tools/hidcap.swift` takes VID and PID as arguments, so the assistant can cross-check outside the app with no hands. `scuf-envision/tools/bragi.swift` already matches 3A08/3A09 only (lines 26–27); it stays that way, with a comment pointing to O10 and a test.
- **Docs:** `docs/protocol/developer-mode-files.md` gets the template `device` and `match` fields, the raw record step, the header's device block, `requestedPath: none` and `deviceReports`, with a fixture test.
- **Raw runs are never committed.** Only the survey's output is, after the scan of safety rule 7.
- **Screen change (mockup A, `docs/mockups/omega-discovery.html`)**, drawn from the owner's real window, stored in `docs/mockups/`, attached as HTML, checked with the longest real "what moved" line (a 64-byte report with motion bytes moving):
  1. the run bar during a raw run: the step text, one live "what moved" line and the device line (product, rate);
  2. the window while a raw row runs: the sidebar with both controllers and the Omega selected; its page has no drawing, so the step's words take its place;
  2a. the picker per controller (the Omega's own rows, the Envision's unchanged, "Every controller" once a row has passed on both);
  3. the everyday window in O3–O6 while the Omega drives the pad: the strip's plain line, and the Developer-only Driver menu line;
  4. the pad-driver picker, only if the owner chooses "I pick it in GDHub";
  5. how a third device gets listening rows.

From O3:
- the tap also decodes with the description's decoder, so pad-side Omega rows use the existing frame path and judges (`DevJudge`, `PadReportDecoder`);
- **a run's mapping is per device.** Today it is the Envision device's (`device.mapping` and `device.lights`, `DevSession.swift:441–442`). For an Omega row it is the Omega's composed mapping, as the engine reports it, with no lights. A test resolves Omega 10's expectations under one library and under separate libraries;
- `controllerActive` for an Omega row comes from the description's presence rule;
- the judge's timing numbers come from `reportIntervalUs`: `heldMaxBlipMs` (5 ms today, tuned on "about 1 ms later", `DevJudge.swift`) becomes two report intervals plus 1 ms, and `stickMinReports` (100, tuned at 1000 per second) is scaled by the rate. A judge test runs at 250 per second.

### 9. The driver path (O9, on the owner's word; its own reviewed sub-plan)

The owner's standing direction (2026-11-09) is that the driver drives the pad. For the Omega it is a separate step only because it needs a driver update. The facts for the sub-plan:
- New personalities are probed at once when the new driver activates (takeover plan results: assumption A10 was refuted). So the tap takes the kernel side of interface 0 from Apple's driver at activation, even while it does nothing. WindowServer loses the Omega's event service while the tap is attached.
- It **cannot hide the Omega from games**: programs that read the HID device itself still see it (takeover plan §2.2).
- The measured kind of gain is about 0.3 ms, against the Omega's own 4 ms report interval.
- A fault in new parsing code takes the pad, the keyboard, the mouse and the Envision's tap down with it (one driver process).

Direction for the sub-plan:
- **project.yml:** a second tap personality, **hand-written in the driver block** so the source hash covers it: VendorID 6940, ProductID 14889 (0x3A29), PrimaryUsagePage 1, PrimaryUsage 5, IOProbeScore 1000, the same class, all integers. A unit test checks the personalities equal the descriptions with `driverTap: true`. (Generating them at build time from JSON outside the hash would let two different drivers carry one build number.)
- **`build-xcode.sh` (lines 184–197)** loops over every `IOHIDInterface` personality and refuses any that lacks VendorID or ProductID, or whose VendorID is one of GDHub's own devices (0x045E, 0x1209). A page 1 / usage 5 personality without a product id would match GDHub's own virtual pad.
- **Who else competes (A14):** before the sub-plan, `python3 -I scripts/tools/personality-scan.py`, extended to 6940:14889/14890/14888 and to any `IOHIDInterface` personality on page 1 usage 5 without a vendor id. A generic Game Pad personality is far likelier to exist than one for page 0xFF58, and Razer and SteelSeries software is installed. The result goes into the protocol doc and is repeated after every macOS update.
- **`Shared/`:** the description's input table travels inside the map blob as a GDHM **source section**. A generic, bounds-checked `gdx_source_decode()` turns the raw report into the canonical 16 bytes, then today's `gdx_eval` runs.
  - Blobs of source kind 1 stay byte-identical.
  - An older driver refuses the new kind with `GDX_E_SOURCE`, which the engine already treats as a refusal.
  - The Swift decoder is the oracle; an Omega golden set goes into the self-test.
  - Alternative for the review: a hard-coded second source kind. It is smaller now, but the next device needs another driver build.
- **Presence inside the driver.** The driver's only neutrals today are tap Stop and the LIVE silence neutral, and an unchanged frame resets the silence clock (`GDHubReceiverTap.cpp:526–529, 597`). A receiver that repeats its last report 250 times a second would never trigger either, and the engine's neutral is skipped while the driver drives (`EngineCore.swift:242`, `VirtualPadSink.swift:765`). So the source section carries the presence rule (the live-byte offsets and the window) and the tap applies it: no change in those bytes for the window means neutral, hold, and no posts until they move again. A golden test: a frozen report with a held button ends neutral on the driver path. Omega 10's "off → neutral" runs on Driver before LIVE becomes the Omega's default.
- **Tap and registry:**
  - the ID and length check per source (`GDHubReceiverTap.cpp:552`);
  - a tap refuses a map that is not for its device;
  - per-source tap slots (today one slot: `gdhr_register_tap_ex` replaces the registered tap and the new tap's Start clears the hold, `GDHubRegistryCore.c:572–597`, `GDHubReceiverTap.cpp:170–171`), with the engine choosing the active source behind a new capability bit (1<<13; 1<<12 is reserved for GDHM2);
  - **devTerminate, root Stop and the terminating flag cover every tap**, through a list in the registry. Otherwise the second tap keeps the driver process alive and the next replacement is deferred until a reboot. A core test: with two taps registered, terminate reaches both;
  - per-source counters and a wider parity frame appended to status2;
  - a second receiver's start never takes the driving tap's slot or clears its hold.
- **Engine:** the stand-down of §4 is lifted for a device whose tap exists. Stall windows are scaled to the measured rate: at 250 per second the 200 ms LIVE window holds about 50 frames, exactly `stallMinFrames` (`TapSupervisor.swift:159, 165`).
- **Sequencing:** remap-step2's GDHM v2 edits the same files. Default: GDHM v2 first, the Omega as its own replacement. One build for both only if the owner says so. Never combined with the RSUGD rename.
- **The swap:** §7.1 U1–U7 as D8 did it, with these changes:
  - U5 is judged by `systemextensionsctl` showing N+1 `activated enabled`, by status2's BUILD field (offset 4, `GDHubProtocol.h:109`) read in the Driver menu, and by a `scripts/dext-log.sh` capture started before U4. The driver logs in every build, but its lines are live-only and never reach `log show`;
  - the rollback fixes remap-step2 S6(d) already wrote are taken into O9's text whichever plan lands first: RB4a–c (judge by the process, RB4b without the terminate flag, the reboot rule), RB5 judged by `systemextensionsctl`, and the latch check before U1;
  - **each receiver's trigger comes from Omega 4.** For the Envision, switching the controller off re-enumerates the receiver (3A08 → 3A09). The Omega's receiver may keep its product id and keep streaming. So for 3A29, U6, RB6 and the crash-loop defence ("switch the controller off before RB1") say "unplug the receiver, wait 5 s, plug it back in", unless Omega 4 shows a power cycle re-enumerates it. L1 runs per receiver (`receiver-check.sh` gets an Omega mode) and records whether the tap attached before the replug;
  - a rollback drill (26 → 25) with both receivers attached, on the branch build, before LIVE.
  - Undo is §7.2 RB1–RB7 with the fixes above.

### 10. The vendor channel (O10, last, on the owner's word; its own sub-plan)

Until then nothing is sent on interface 1, and no sender exists for the Omega (§5).

Order when the owner wants lights, battery or keys handed to the app:
0. **Look before sending anything.** The Omega is set up by the SCUF app, whose protocol nobody has identified; a guessed byte could mean something else on an unknown parser (an update channel, for example). So first a USB capture of the SCUF app or iCUE talking to the receiver, on the Shadow PC or another Windows machine, with the owner's OK before anything is installed or started there. A capture is allowed; disassembly is not.
1. **Who else is on the channel.** The template first records the programs holding interface 1 open, and asks the owner to quit SteelSeries Engine (or records that it runs). "A reply we did not ask for" is a listed outcome.
2. **A GET-only discovery template.** The first GET is one seen in the capture. Frames carry no report ID. An allow-list holds the command byte **and the property numbers**; everything else is refused. Every outcome is listed: answered, no answer, error status, a reply we did not ask for, the receiver disappeared or came back with another product id (then: unplug the receiver at once), Something else, Not sure.
3. **A `transport` section** in the hardware description (report ID or none, frame length, offsets). `BragiPacket`'s framing, decoding and matching read it, as do both senders (`InterfaceFourReader.swift:92`, `ControlInterfaceLink.swift:18`). The Envision's bytes stay pinned (`BragiHandleFrameTests`), and the engine keeps one send function.
4. **One control, takeover and hold per device,** with the per-device in-flight file of §5.
5. **Each write area** (software mode, lights, key table) is added to `omega-hardware.json` only after its own consented test, under the takeover guard. Before it, a test records the **measured way back** for that area: controller off and on, receiver replug, or a lapse after N seconds. On the Envision "off and on undoes everything" is known only for the controller.
6. **Nothing is ever written to the receiver itself (target 08) in this plan.**

### Checked against the code

Corrections to v1's map, and what the reviews changed:
- `App.swift`: the single device is at lines 10 and 55–58, the sidebar at 369–377, the menus at 337–350. The Controller menu is bound to `controllerStatus` (lines 72, 346), not to `model.envision`.
- The supervisor needs no new stand-down state: an `.unsupported` mapping offer already does it (§4).
- `Sources/GDHub/Shared/` is app code, not the driver's `Shared/`. Editing `ControllerStatus.swift` there does not move the driver hash.
- Shared paths the first map missed: `state/profiles-testset.json`, and the profiles name inside `HardwareDescription.files`.
- Mapping mode does not need an active controller (`ModeGate.canBeginRemapping`), so remaps can be made on the Envision's drawing while only the Omega is plugged in.
- The owner's data folder holds one local Developer template, row 25 of the Envision's list. It keeps that number, because each controller has its own list.
- The rename in O5 is larger than v1 said: `EnvisionProDevice` is named in 26 source files (13 under `UI/`) and 23 test files, and `EngineIsolationTests` names `Devices/EnvisionPro/…` paths.
- The count and outcome tests to touch are: `DevTemplateTests:542, 666, 679` (the local template at index 24), `DevControllerTemplateTests:339`, and `testEveryQuestionHasAnAnswerForEveryOutcome` in three places (`DevControllerTemplateTests:325`, `ProfileTemplatesTests:218`, `HoldCheckTemplateTests:110`), each scoped to its own rows.
- Send and get-report call sites today: `HIDMonitor.swift:139`, `ControlInterfaceLink.swift:18`, `InterfaceFourReader.swift:92` (the Envision's control channel), `VirtualPadReader.swift:199` (a get on GDHub's own pad) and `scuf-envision/tools/bragi.swift:48`.

## Templates (Developer picker; each a saved template)

Rules for every row:
- Back is always there.
- Every question lists every outcome the owner could see, with "nothing changed" near the top, then "Something else" (typed) and "Not sure". No answer appears twice.
- A timed question has one answer per kind of change (at least six answers), and moves on by itself.
- Rows are named in chat by controller, picker number and title, exactly as the picker shows them ("Omega 2. Every control, one by one (listen only)"). Numbers are re-checked against the picker's per-controller order before quoting.
- These rows are the Omega's own list (`device: "omega"`), numbered from 1. The Envision's rows 1–24 and its local row 25 keep their numbers and bytes. The count tests count per controller.
- The outcome test is extended to every built-in of every device, with a check that no template hides Back.
- **Consent inside the row.** A row that asks the owner to switch the Omega off, open the faceplate or plug in the cable opens with the consent ask ("Go on" / "Stop"), saying in plain words what it will ask. "Stop" ends the row with nothing lost.
- **GDHub writes nothing in any of these rows.**

| Row (the Omega's list) | Title (as the picker shows it) | Phase | Steps, and what it settles |
|---|---|---|---|
| Omega 1 | Is the controller linked? (rest, hands, PS) | O2 | **Asks:** the platform switch; the connection; the light; the sound output; whether Shadow or the Windows VM runs; the unit's history.<br>**Raw records:** 10 s lying still; PS pressed once; 10 s held still in the hands; a slow tilt; a slow circle of each stick; a slow pull of L2 and R2.<br>**Settles:** whether the first capture had a linked controller; the noise mask; ranges; the rate; which bytes move when live; whether reports keep coming while still |
| Omega 2 | Every control, one by one (listen only) | O2 | **Opens with:** the light's colour now.<br>**One raw record per control:** D-pad ×4; ✕ ○ □ △; L1, R1; L2 and R2 (in each trigger-switch position, only if the unit has them); L3, R3; Create, Options; PS (short); touchpad click, one finger, two fingers; P1–P4 and S1, S2 (each first asking "is it fitted?"); G1–G5; any button not listed; Profile once, last.<br>**After each G-key and Profile:** what the Mac, the headset or the light did.<br>**Ends with:** Profile pressed until the light is the first colour again, and a check.<br>**Settles:** the button table of §2; whether extras have own bits; whether interface 1 says anything |
| Omega 3 | Paddles, side buttons and G-keys in each of the controller's own profiles | O2 | **Steps:** each paddle and side button alone, then with ✕ held, **then G1–G5 once each (V3.5 P5, version 2)**, in each onboard profile (stepped by the owner's Profile press, the colour asked each time). Ends with the light put back and checked.<br>Nothing is programmed on the controller.<br>**Settles:** an own bit beside the button it sends, or only that button; whether G1–G5 still send keys 1–5 in the other two own profiles |
| Omega 4 | Off, on, sleep and wake | O2, only with the owner's yes to off and on | **Opens with** the consent ask, then "how do you switch it off?".<br>**Timed questions, recording throughout:** off with **L1 and G1 held (V3.5 P3, version 2: does G1's key-up arrive at power-off?)** (20 s); on; the controller's own sleep (up to 12 minutes; you can put it down); PS to wake; the charging cable plugged in while on wireless, **then ✕ and G1 pressed with the cable in (a 10 s window: which stream carries the presses, the receiver's 3A2A or the cable's 3A28)**; the receiver unplugged and back; Mac sleep and wake.<br>**Settles:** the presence rule (§3), including whether a held button stays in the repeated report; whether charging shows in the report; what re-enumerates the receiver |
| Omega 5 | The PlayStation / PC switch | O2, only with the owner's yes to the faceplate | **Opens with** the consent ask.<br>**Steps:** the faceplate off, the switch to PC, off and on; what appears (product id, name, interface classes, descriptor hash, from the tap and the USB watcher); ✕, L2, a paddle and G1 recorded if a HID report exists; the switch back.<br>**Ends with** "is it as it was?".<br>**Settles:** whether the PC position shows the extras separately or runs faster |
| Omega 6 | Who else sees it or holds it (PC position: Mac, Steam, Shadow, GeForce NOW) | O2 **after Omega 1–4**, again in O4 | **V3.5 P4, version 2, for the PC position:** its match lists **no** `usbInterfaces` (GDHub's own tap would hold interface 5), and `watchUSBHolders` records, registry only, who has interface 5 open at the start and end of every step.<br>**Opens with** the consent ask (Steam, Shadow and GeForce NOW may be started), then the light.<br>**Asks:** System Settings → Game Controllers (is anything listed); then for each of Steam, Shadow and GeForce NOW: start it, a 5 s listening window, ✕ and G1 pressed (what reacted, "a digit 1 was typed in it" among the answers), quit it.<br>**Ends with** "is the light as it was?".<br>**Settles:** which program takes the Xbox channel; double input; whether G1's digit reaches a program |
| Omega 7 | By USB-C cable | O2, only if the owner says yes to the cable | **Opens with** the consent ask.<br>**Steps:** the connection switch to wired, the cable in; product id, descriptor, the Game Controllers list; a few presses; back to wireless, and a check.<br>**Settles:** the cable identity (3A28?) |
| Omega 8 | G-keys and Profile: what each one does (listen only) | O2 (added 2026-12-05; the owner: "lets sort with G1-G5 first", "include profile as well") | **Asks:** a headset on the controller's jack; where the Mac plays sound; the light's colour.<br>**Listens, with the receiver's sound device watched (volume and mute, read only):** G4 once, then three times; G2 the same; G3 once and again (mute and back); G3 held 2 s three times (sidetone round trip); G1; G5; Profile once, then until the light is back. Never holds Profile.<br>**Settles:** whether G2/G3/G4 reach the Mac as volume or mute changes of the receiver's sound device (GDHub could then notice those presses without changing the controller); whether G1/G5 or Profile show anywhere |
| Omega 9 | The touchpad's touch | O2 (V3.5 P6) | **No consent** (only touching). **Windows (5 s):** one finger rests on the left half, then the right (slide a little, lift); the left half pressed down, the right half pressed down; one finger slid from left to right. **Asks:** did the Mac's pointer move (did not move / moved with my finger / jumped / clicked something).<br>**Settles:** whether the PC position reports the touch position (the keyboard interface's digitizer report 0x02) so the halves can be told apart; whether the pad moves the Mac's pointer |
| Omega 10 | Every control reaches the game pad (App) | O4 (version 2 in O7) | **Judged against the Omega's own composed mapping:** sticks, triggers, D-pad, face buttons, bumpers, L3/R3, Create, Options, PS.<br>**Extras:** paddles, side buttons and G-keys send "exactly one pad item or none", named in the result.<br>**Then** (only with the yes to off and on): the controller switched off → the pad neutral within the presence rule's time.<br>Steps name controls in words until the Omega has its drawing |
| Omega 11 | With the Envision: which one drives the pad | O4, only with both receivers plugged in | Runs unpinned. A press on each in turn, judged by the owner's rule; a touch of the other controller during a hold; the driving one switched off → the other takes over, nothing stuck; the Envision driving again → its driver path back after 2 s (the Driver menu's state recorded) |
| Omega 12 | Latency at 250 per second (App) | O4 | The shape of "9. Latency: controller to pad, per press (App, then Driver) — T8 gate", on the App path only (`paths: ["engine"]`).<br>**Gate (proposed, from the Envision's App-path numbers; fixed in plan v3):** from the receiver's kernel timestamp to the pad, buttons p50 ≤ 0.5 ms and p99 ≤ 2 ms. The controller's own 4 ms report interval is outside this number |
| Omega 13 | The drawing follows every control | O7 | Each control lights its button, sticks move their dots, triggers fill |
| Omega 14 | A remap made on its own drawing (App) | O7 | Cross sent to Y and back; the touchpad's choice |

Rows for O8, O9 and O10 are written with those phases.

**Answer lists** (written out in the templates; "Something else" opens the text box):

- **Omega 1**
  - Platform switch: PlayStation / PC / I have not opened the faceplate / Something else / Not sure.
  - Connection now: Wireless, with the receiver / By cable / Bluetooth / Something else / Not sure. (Cable or Bluetooth: the row stops with a note that these rows need the receiver; nothing is asked to be opened.)
  - The light now: Off / One steady colour / Blinking / Changing colours / Something else / Not sure.
  - Sound output in System Settings: The Mac's own speakers / The SCUF OMEGA receiver / A headset or other speakers / Something else / Not sure.
  - Shadow or the Windows VM running: Neither / Shadow / The Windows VM / Both / Something else / Not sure.
  - The unit's settings: Never changed / Changed in the SCUF app / Paddles set on the controller itself / Bought used, I don't know its history / Something else / Not sure.
- **Omega 2**
  - The light's colour (also in Omega 3): Off / Red / Green / Blue / White / Yellow / Orange / Purple or pink / Something else / Not sure.
  - Trigger switches: Yes, on both triggers / On one trigger / No / Something else / Not sure.
  - Each paddle: Fitted / Removed / Something else / Not sure.
  - After each G-key and Profile: Nothing I could see / The Mac's volume changed / The receiver's own volume changed / The microphone muted or unmuted / A sound in the headset / The light changed colour / The light blinked / The light went off / The light went white / The controller switched off / Something on the Mac's screen changed / Something else / Not sure.
  - Any other button: No other button / Yes (type its name; a record step follows) / Something else / Not sure.
  - The light at the end (also Omega 3 and 6): The same as at the start / Another colour / Off / Blinking / Something else / Not sure.
- **Omega 4**
  - How you switch it off: Hold PS / A power switch or button / It only turns off by itself / Something else / Not sure.
  - Off (timed): Nothing changed / The light went off / The light blinked, then went off / The light changed colour / The light stayed on / It was already off when the step began / Something else / Not sure.
  - On (timed): The light came on steady / It blinked, then went steady / It keeps blinking / It did not come on / It was already on / Something else / Not sure.
  - Own sleep (timed, 12 minutes): Nothing changed in 12 minutes / The light went off / The light dimmed / The light blinked / The light changed colour / It was already off / Something else / Not sure.
  - Wake: PS woke it / Another button was needed / It did not wake / It was not asleep / Something else / Not sure.
  - Charging cable in: Nothing changed / A charging light came on / The light changed colour / The controller stopped working until unplugged / The Mac showed a new device / Something else / Not sure.
  - After the receiver replug, and after Mac sleep: It worked again at once / After pressing PS / Only after switching off and on / It did not work again / Something else / Not sure.
- **Omega 5 and 7, the end check:** Back as it was / Still the other identity / Nothing appears on the Mac / The controller turned off / Something else / Not sure.
- **Omega 6** (version 2, the PC position)
  - Game Controllers list: Nothing listed / SCUF Omega listed / Another controller listed / GDHub's pad listed / Something else / Not sure.
  - Start a program: Started / Not installed / It would not start / Something else / Not sure.
  - Each program, ✕ and G1 pressed: Nothing reacted / Only GDHub's pad reacted / Only the Omega reacted / Both reacted (two controllers) / A digit 1 was typed in it / Not installed or not tried / The Omega stopped working on the Mac / Something else / Not sure.
  - Quit a program: Quit / It would not quit / I left it open / Something else / Not sure.
- **Omega 9:** the pointer: It did not move / It moved with my finger / It jumped / It clicked something / Something else / Not sure.

## Phases

Implementation is sequential: one implementer at a time, the full suite green before every install, commit and push after each phase.

Models (the owner's rule):
- planning and reviews: opus/xhigh;
- Swift: sonnet/medium;
- the reader, the arbiter and the stand-down, the per-device paths, `ControlMapping`'s change and `DevRawTap`: sonnet/high;
- mechanical renames, builds and test runs: haiku/low;
- dext C and C++: sonnet/high;
- opus/high only for a bug sonnet cannot fix.

| # | Id | Title | What it delivers (done when) | Owner's hands? | Status |
|---|---|---|---|---|---|
| 1 | O0 | Plan, reviews, the owner's OK, mockup A | Reviews folded in (this v2). **The owner's OK on plan v2, quoted in "Answers".** The "Before O1" answers quoted (question 4 was answered on mockup A v1, 12:48). Mockup A approved. This plan, the protocol doc and the captures committed after the scan. HANDOFF gets an "in flight" entry. No-hands baselines recorded in the protocol doc: `sdlmatch` (done today), `gcprobe`, the personality scan, the other programs on the receiver | The OK; four short answers; a look at mockup A | ✅ done 2026-12-05 12:57 ("apprall") |
| 2 | O1 | Listening tools (app-only) | `scripts/tools/commit-scan.py` first; the sidebar list with the Omega (description step 0: id, name, identities; a registry-only watch) and its page without a drawing; the picker per controller with "Every controller"; `DevRawTap`, the USB watcher, the raw record step, the template `device` and `match` fields, the gates, Omega 1–7 with their answer lists, `raw-survey.py`, serial redaction, `hidcap` arguments, the Python readers' refusal, `developer-mode-files.md`. Installed; owner's files equal to their copies; engine steady for 30 s; the open result logged | None, unless macOS asks for an approval in System Settings | ✅ done 2026-12-05 14:38 (installed app-only, driver 25; see "O1 result") |
| 3 | O2 | The owner's listening sittings; findings; plan v3 | Omega 1, 2 (both positions), 7 and 8 (both positions) run; findings in the protocol doc and "Results". **Gate answered in "Plan v3 (after O2)": the PC position first** (proposed, V3-Q1). Left: **P4** (Omega 6) and **P3** (Omega 4, deferred by the owner 2026-12-07; needed before O3's install, not its build); P5 and P6 done 2026-12-06, V3-Q1, V3-Q6, V3-Q8, and **the owner's OK on plan v3, quoted**. Nothing of V3.3 is built before the OK | **Yes**: P3–P6 (about 30 min), the three answers, the OK | ▶ current (plan v3 approved 2026-12-06 00:02; P3–P6 next) |
| 4 | O3 | The Omega drives the game pad in the PC position (engine, App path; app-only) | After the OK and V3-Q6 = Yes. **First P1 and P2** (V3.5; each an asked install, P2's probe removed by a later asked install). Then V3.2–V3.3: `XInputPadDecoder` with its layout guard; `XInputPadReader` (written apart from the app's backend, queue-based, IN only); `KeyListReader`; the G-key sources from `signals`; `KeyMute` beside an unchanged `ConsumerKeyMute`; the read-only interface lease for listening rows; the engine mirror for the monitor (after mockup C v2, as V3-Q5 says); description step 1; a presence and meter per device; `PadArbiter` with the gate, the start rule, the pin and the 2 s re-arm; the stand-down by mapping offer; `composed(bindings:)`; `disabledDevices`; status `devices` and the strip line (mockup A); Omega 10–12 for the PC position. Tests and checks: V3.8. Installed (asked first); judged by P1's log | P2: G1 pressed and held; the Envision plugged in once: "1. Full check" on Driver | O3a, O3b, O3c-1 shipped ✅ (2026-12-08); O3c-2 (the monitor's mirror chips, mockup C v2) planned |
| 5 | O4 | The owner plays with the Omega | Omega 10, 11 (and 33) pass; Omega 6 again with GDHub's pad on; the owner's word after play. Fixes go in as app-only installs, between phases | **Yes** | planned |
| 6 | O5 | Devices as data, step 2 (app-only, no visible change) | `DeviceFiles` and per-device stores; `HardwareDescription.files` retired as a source; no sender without a control channel; the control lists in the description (§6's table); `EnvisionProDevice` → `ControllerDevice` (a mechanical commit of its own, `EngineIsolationTests` paths updated); the three `HIDMonitor` fixes; interface 4's matching from the description. Installed; every Envision file equal to its copy; nothing on screen changed | "1. Full check" on Driver, with the Envision plugged in | planned (O5a installed 2026-12-08 15:37; the rest later) |
| 7 | O6 | Mockup B | `docs/mockups/omega-devices.html` approved. Can be drawn from O2 on (docs only) | Review; the "before O7" questions | planned |
| 8 | O7 | The Omega in the window (app-only) | Mockup B built: the Omega's drawing on its page, menus following the selection, Omega layout, pictures and descriptions, capability gates, Learn and Mapping on the Omega, the engine watching the Omega's mapping file; Omega 13, 14 and 10 v2 | Check the drawing; Omega 13, 14; "1. Full check" on Driver | ▶ current (O7a-O7h installed; the trackpad, Button Shifters and TrackPad Shifters confirmed on the hardware 2026-12-09) |
| 9 | O8 | Extras from the findings (app-only) | Scope set by O2 and V3.4: the G-keys are done in O3; paddles and side buttons get places of their own only if SCUF's app can set them to keys (V3-Q4, a listening row first); Profile moves to O10; the touchpad has no place of its own in the PC position (P6: one button, Back); Profile as V3-Q8 answers. The PlayStation position as a second identity on the owner's word. **Mockup B updated and approved first.** Each with its own rows | Its rows; "1. Full check" on Driver | planned |
| 10 | O9 | The driver path for the Omega (**on the owner's word**) | Sub-plan reviewed; mockup for the Driver menu's wording; built on a branch; the swap by §7.1 with §9's changes; Omega 10–12 on Driver shadow, then Driver; "1. Full check" on Driver for the Envision | **Yes**: the swap, power cycles, the receiver replug | planned (conditional) |
| 11 | O10 | The vendor channel: lights, battery, keys (**on the owner's word**) | Sub-plan reviewed; the capture first; GET-only discovery; each write area after its own consented test; mockup B updated first | **Yes** | planned (conditional) |
| 12 | O11 | Results, docs, HANDOFF | Protocol doc final; ledger closed; HANDOFF; a "devices as data" section in ARCHITECTURE; pushed | None | planned |

Why this order:
1. Listen before anything is designed for good.
2. Play next, because the engine path is small and writes no file.
3. Per-device files before any Omega file can be saved.
4. The window after its mockup.
5. The driver and the vendor channel last, each on the owner's word.

HANDOFF's "State of the Mac" gets a line after every install.

## Working beside the other plans

- **Remap-step2 S5–S6 stay on a branch** and merge at S7, the way D8 was built. S5 puts GDHM v2 into the root `Shared/`, and from then the guard refuses `--same-build` (remap-step2: "the next install is S7"). On `main` that would block every app-only Omega install, including the fix for an engine crash loop. If the owner wants S5 on `main` instead, O1–O8 pause from S5 until S7 is installed.
- Before every O install, `Xcode/dext-source.hash` must still read `25 …` (the guard checks it; the step says so).
- **Each O phase lands whole** on `main` (or on a branch merged at its install) before any install. Fixes for app-profiles P7 go in only between O phases, so half-done Omega code never ships inside another fix.
- **Each install's commit is recorded as the "last good build"**, and its worktree is kept for a crash-loop rollback.
- O5 changes `ControlMapping`, `MappingStore` and the profile paths; S5's Swift side changes `MapBlobEncoder` and its pins. O phases go to `main`; the S5–S6 branch rebases on them. `GDHMv1PinTests` and `MappingPinTests` stay byte-identical through both.
- O9 is sequenced with S5–S7 (§9).

## Install and undo

**Before every install:**
1. Copy to `~/GDHub-rollback/pre-omega-<phase>-<MMDD-HHMM>/`:
   - `envision-pro-layout.json`, `envision-pro-mapping.json`, `envision-pro-profiles.json`;
   - `state/` (for restore);
   - `dev-scripts/` (the owner's own template);
   - the `devices/` folder once it exists;
   - the current `/Applications/GDHub.app`.
2. Check that no `*.before-edit.json` exists while Edit layout is closed. If one does, stop and find out why.

**App-only install (O1–O8):**
1. Quit GDHub.
2. `scripts/build-xcode.sh --no-open --release --same-build`. Its guard accepts driver 25 only while `Dext/`, `Shared/` and the driver block are unchanged, which also proves they are.
3. `open /Applications/GDHub.app`.

**After every install:**
1. `cmp` the files the owner made: layout, mapping, profiles, `state/controller-hold.json`, `dev-scripts/`, and `devices/`. They must be identical.
2. The rest of `state/` is rewritten by the running engine (`engine-controller-status.json` and `engine-tap-status.json` on change and every 30 s, `controller-hold-setups.json` at each set-up, `profiles-state.json` on each profile switch). Those are compared by meaning only: the active profile is the same.
3. Watch the engine for 30 s:
   - `launchctl print` shows runs = 1 and state running;
   - no new `GDHub-*.ips`;
   - `state/engine-tap-status.json` says connected, build 25.
4. On a crash loop, reinstall the last good build first, then debug. `disabledDevices` is the quicker lever if only the Omega's reader is at fault.

**Undo (app-only).** The engine runs from the same bundle and a running engine keeps executing the old file, so a plain copy is not enough:
1. Quit GDHub.
2. `scripts/engine-agent.sh bootout_wait`.
3. `rm -rf /Applications/GDHub.app && ditto <archive>/GDHub.app /Applications/GDHub.app`.
4. `scripts/engine-agent.sh install`.
5. `open /Applications/GDHub.app`.
6. Compare the owner's files, run the 30 s watch, and check `state/engine-tap-status.json` reports build 25 connected.

**What an older build would lose** (copy these aside before rolling back past the phase; put them back when rolling forward):

| Rolling back past | An older build… | So first copy |
|---|---|---|
| O1–O4 | reads everything; it only cannot show Omega run reports | nothing extra; **past O3 (v3):** unplug the Omega's receiver and plug it back in, then check that G1 types "1" (clears a key silence a crashed engine left; the scoped `hidutil` command is in V3.3) |
| O5a and later | an older build reads Omega-owned profiles as the Envision's and drops their owner at its next save | copy `envision-pro-profiles.json` aside before rolling back past the first Omega profile; put it back after rolling forward (`profile-backups/` also keeps the replaced file) |
| O5 | ignores `devices/`; ignores `deviceID` in the in-flight file (which exists only during a controller change) | nothing extra, but never roll back while a controller change is in flight |
| O7a (and O3b) | shows none of the Omega's Mapping mode; the Omega's G-key picks in the library are the Omega's own profiles (as O5a); an older engine has no key silence, so G1–G5 keep typing their digits | nothing extra; after a rollback past O3b unplug and replug the receiver (the same undo as O3) |
| O7 and later | **drops output ids it does not know** (`touchpad`) from the profiles file at its next save (`ControlMapping.swift:619–622`). With one library that is `envision-pro-profiles.json` | the profiles file and `devices/` |

**Driver phase (O9):** §7.1 U1–U7 and §7.2 RB1–RB7 as in §9, with the driver-25 app archived first.

## Verification per phase

After every install that changes the engine or the window (O3, O5, O7, O8), the Envision is checked too: the owner plugs its receiver in, the engine reaches LIVE on driver 25 (`scripts/receiver-check.sh --expect-if3 GDHubReceiverTap`, status2 says LIVE), there is no fallback, `tapBreakerTrippedAt` is absent, and the owner runs "1. Full check" on Driver.

| Phase | Unit tests (no hardware) | On this Mac, no hands | The owner |
|---|---|---|---|
| O0 | — | The commit scan is clean; `gcprobe`, the personality scan and the receiver's other clients recorded | The OK; answers; mockup A |
| O1 | **Raw record core,** with synthetic 64-byte reports: mask, window, press changes kept, every-Nth for noise, cap, summary of bytes 7–63, attach/detach, both gates.<br>**A row-28-shaped template completes** on a synthetic stream that repeats, then stops, then changes product id.<br>**Templates:** `device` and `match` decode; rows 1–24 byte-identical and rows 1–12 SHA unchanged; Omega 1–7 equal the generator and validate; every ask answered (the outcome test over all rows); Back present; the report header unchanged for Envision runs.<br>**Source scans** (safety rule 1's list) on `DevRawTap` and the USB watcher; no serial read; no serial-like key in reports and fixtures; a raw row never calls `DevInputPathControl`.<br>**Repo test:** every set-report and get-report call site is one of the known ones.<br>**Python:** `raw-survey.py`, the redaction, the Envision readers' refusal | `hidcap` shows the receiver still streams and Apple's driver is still on interface 0; the picker shows rows 1–24 unchanged; the tap's open result and access check logged | An approval in System Settings, only if macOS asks |
| O2 | — | Each run read with `raw-survey.py`; the scan before anything is committed | Omega 1–7; the gate; the OK on plan v3 |
| O3 | **For the PC position, V3.8 replaces this decoder line** (the HID report-0x01 decoder below is O8's PlayStation identity). **Decoder (PlayStation):** the idle frame gives the neutral frame; every table row with a synthetic press; scale ends 0, 128, 255; hat 8–15 → 8; wrong ID or length refused; extra bit 6 never set; no allocation on the hot path; a changed descriptor is refused.<br>**Factory bindings:** equal `ControlMapping.default`; the sink reports the C core for the Omega's mapping.<br>**Presence:** the chosen rule with off/on sequences; a frozen report with a held button → neutral; wake → every presence asleep until live reports.<br>**Arbiter:** every rule the owner may pick; the start rule (engine start with only the Omega active → pad published, the first press posted); a change lets go of held keys, goes neutral and resets the echo state; keys, mouse buttons and pointer fire only from the driving device; the Envision asleep or unplugged while the Omega drives → no release, no neutral, no change to `controllerActive`; the pin during a Developer run.<br>**Isolation:** Omega frames never reach the Profile edge, live watch, the ring or the supervisor's counters.<br>**Supervisor:** the offer is `.unsupported` while a tap-less device drives; no blob is ever built from its mapping; no fallback or limiter entry; LIVE → stand-down opens the gate with the neutral first; the Envision arms again after 2 s; 50 quick switches; Envision-only wiring byte-identical; the adopted-pad start.<br>**Parity:** the C core and the Swift mapper agree on Omega frames.<br>**Developer:** Omega 10 resolves from the Omega's mapping under both library choices; the judge at 250 per second; Omega 10's ready gate with the driver path stood down.<br>`EngineIsolationTests` lists updated; `disabledDevices` | The standalone receive-only check, before the install. Engine log: the access check and open result, the Omega reader opened, its presence changes, "pad driven by". The virtual pad is listed once. Engine CPU over 60 s with the Omega off against unplugged. With the Envision plugged in: LIVE on driver 25, no fallback, no latch | "1. Full check" on Driver (Envision) |
| O4 | — | — | Omega 10–12; Omega 6; play |
| O5 | The Envision's file names are the literal strings; no shared paths; the profiles name comes only from `DeviceFiles`; a snapshot of one device is never recovered into another; an in-flight file of another device is refused; **the set of send sinks is empty for the Omega and `sendOutputReport` refuses it**; the control-list pins; the description codec; `GDHMv1PinTests`, `MappingPinTests`, golden tests and Developer SHA pins unchanged; `controlDevice` never falls back; synchronous routing by device; `RealSupportFolderTests` extended | Screen and files unchanged; with the Envision plugged in, engine LIVE on driver 25 and L1 | "1. Full check" on Driver |
| O6 | — | Mockup in `docs/mockups/`, attached as HTML | OK on the mockup |
| O7 | `omega-layout.json` decodes and round-trips; the layout script's gutter reset and dropped lights; the Envision's bundled layout is byte-identical; capability gates hide items; a touchpad remap survives decode, save and `Profile.normalised`; learn on Omega frames finds sticks and triggers; the Omega mapping watcher | Both devices in the sidebar; Restore lists per device | The drawing; Omega 13, 14, 10 v2; "1. Full check" on Driver |
| O8 | Per finding | — | Its rows; "1. Full check" on Driver |
| O9 | Golden vectors C against Swift; the frozen-report neutral on the driver path; personality pins for both taps equal the descriptions; terminate reaches both taps; per-source registry; `--check` before and after | The personality scan; build 26 activated (by `systemextensionsctl`, status2 BUILD, the log capture); self-test passes; L1 per receiver; shadow parity with 0 mismatches; the rollback drill with both receivers; data compare; crash watch | The swap; rows on Driver |
| O10 | Per sub-plan | The clients of interface 1 recorded | Consent for each test |

## Safety rules (they hold in every phase)

1. **GDHub sends nothing to the Omega or its receiver** until the owner says yes for that one test (O10).
   - No output or feature report on interface 0 (0x02, 0x03, 0xE0, 0xF0–0xF2), not even a read of a feature report.
   - Nothing on interface 1.
   - Every open is non-exclusive; no seize without the owner's word.
   - **The one seize, on the owner's word (2026-12-10 09:09, "Yes, engine first"; O7m):** the engine's `KeyListReader` opens the PC-position receiver's keyboard interface (page 1, usage 6, matched by the description's key list) with `kIOHIDOptionsTypeSeizeDevice` first, so nothing else receives its raw reports, and GDHub then sends every key itself. If macOS refuses the exclusive open, the reader logs one notice with the refusal in words and opens it non-exclusively exactly as before (the key silence stays on). No other file may name the seize option (a source scan over the whole source tree pins `KeyListReader.swift` as the only one). Nothing persists: the seize ends with the engine process, and an older build opens shared. The driver route is still not taken.
   - **The one exception, on the owner's word (2026-12-05 19:43, "yes, build it"):** a listening row may open a USB interface that no driver and no program holds — the controller's XInput interface (class 255/93/1) — and read its interrupt IN endpoint only. No OUT endpoint, no control request, no configuration change; source scans pin it (`DevUSBInterfaceTap.swift`).
     **Widened on the owner's word (2026-12-05 21:07, "Yes, build it" on mockup C):** the Developer input monitor may open the same interface the same way while it is shown, and lets go of it when hidden, when its window closes, and before a Developer run starts.
   - **Source scans** pin this for every file on the Omega's path (`DevRawTap`, the USB watcher, the reader, the decoder) and for `scuf-envision/tools/` and `scripts/tools/`. Forbidden there: `IOHIDDeviceSetReport`, `IOHIDDeviceGetReport`, `IOHIDDeviceSetValue`, `IOHIDDeviceGetValue`, `IOHIDDeviceCopyValueMultiple`, `IOHIDTransaction`, `IOHIDDeviceSetProperty` (a ReportInterval change alters USB polling for every program), `kIOHIDOptionsTypeSeizeDevice`, `DeviceRequest`, and the serial-number keys. A repo test lists every allowed set-report and get-report call site.
   - Other software may write to the Omega by itself (Steam, SteelSeries Engine). GDHub does not, and the protocol doc says so.
2. **The driver:**
   - nothing in `Dext/`, `Shared/` or project.yml's driver block changes before the owner says so;
   - a driver change follows §7.1;
   - never kill the driver process; no `sudo`; never `systemextensionsctl uninstall` or `reset`;
   - no disassembly of Corsair or SCUF binaries, the firmware updater included.
3. **The owner's data:**
   - tests use the throw-away folder;
   - O1–O4 create no new kind of data file, apart from Developer run reports in `dev-runs/` and new fields in the engine's own status files;
   - files become per device (O5) before any Omega file is saved;
   - the Envision's names stay byte for byte;
   - copy before and compare after every install;
   - never relaunch while Edit layout is open.
4. **The Envision works as today in every phase:**
   - its files, driver path, hold, profiles, volume keys and rows 1–24;
   - GDHM v1 bytes and pins;
   - no Omega frame, interface or count reaches its supervisor, Profile edge or control;
   - the driver is never offered an Omega mapping;
   - it is checked on hardware after every engine or window install.
5. **One controller drives the one pad,** by the owner's rule. A change goes neutral and lets go of everything held first. A controller that does not drive sends nothing.
6. **The controller's own settings are never changed by GDHub.** A row may ask the owner to do something to the controller only after the consent ask inside that row, and it always ends with "put it back" and a check. A Profile press counts: Omega 2 puts the light back to its first colour.
7. **Public repository:** no serial numbers, e-mail addresses, home paths or unit identifiers in committed files, fixtures, reports or transcripts. **The scan is a script** (`scripts/tools/commit-scan.py`, built first in O1; the commit of 2026-12-05 was scanned by hand with the same checks), run before every commit of this plan:
   - it reads the receiver's live serial from the registry into memory, never writing it anywhere, and searches the staged files for it;
   - it searches for home paths, e-mail addresses, provisioning identifiers, location ids, the host name, and the controller's radio address if one is ever learned;
   - raw runs and raw captures of bytes not yet understood are never committed; only survey output is;
   - no transcript of the 2026-12-05 session is committed before O1's serial redaction lands.
8. **Every hands-on check is a saved template** with Back, every outcome, "Something else" and "Not sure". Named by number and title.
9. **After every install,** the 30 s engine watch; on a loop, the last good build first.
10. **Hidden, not greyed.** Developer things behind GDHub ▸ Developer. Mockup first for every visible change, in every phase.
11. **No SCUF ids in features,** the Developer listening tool included: features read the device description, and listening rows read their own `match` data.
12. **The owner's words decide.** They are recorded under "Answers" and not re-argued. The owner approves each plan version before building starts on it.

## Risks

- **Paddles, side buttons and G-keys may have no bits of their own in the PlayStation position.** GDHub then cannot remap them apart from the button they are set to. Options at the O2 gate:
  - use the PC position, if Omega 5 shows them there;
  - use the cable, if Omega 7 shows them there (Apple's database suggests it);
  - accept it;
  - set them on the controller to buttons you do not otherwise use and remap those. This one leans on the controller's own profiles, against your 2026-11-29 direction, so it is listed last.
- **G2–G4 keep their volume and mic job.** It is fixed inside the controller and the receiver has no volume keys GDHub could silence. Your rule is "if mapped, it means it is mapped". Until the vendor channel (O10) can change it, GDHub cannot keep that rule for these three keys; the O8 question asks what to offer.
- **A stuck button.** If the receiver repeats the last report, a button held at power-off stays held. The presence rule is required before O3 installs, and Omega 10 tests "off → neutral". It protects GDHub's pad only, not programs reading the Omega itself.
- **Double input in games is likely.** *(v3: PlayStation position only; for the PC position see V3.0–V3.1.)* Apple's driver owns the Omega's standard Game Pad, and SDL-style matching already lists it on this Mac. Steam (SDL may treat it as a PS5 pad), Shadow and browsers may see it beside GDHub's pad. Omega 6 measures it. A driver tap cannot hide it. Hiding needs a seize (which would also cut the app's own read, and may need rights the engine lacks) or a USB-level claim that the takeover plan rejected.
- **Other software writes to the Omega.** Steam may set its light when it treats it as a PS5 pad. Omega 6 warns and checks the light after.
- **The limiter latch.** Omega frames reaching the supervisor's counters could switch off the Envision's driver path. The isolation tests and the Envision's hardware check are O3 gates.
- **The stand-down next to the driver path.** It reuses a path that exists, but leaving LIVE through it is new use. Tests cover it, the re-arm waits 2 s, and Omega 11 checks it with both receivers.
- **The Omega's reader misbehaves inside the engine.** The Envision's pad lives in the same process. `disabledDevices` turns the reader off without a reinstall.
- **The report layout changes under the decoder** (a firmware update from the SCUF app, the Mecha variant, another receiver revision). The descriptor hash guard refuses to decode and says "unknown layout".
- **The layout incident again.** Fixed paths with two devices. O5 lands before any Omega file can be saved.
- **Wrong-device control writes.** The 0xFF42 fallback is removed, and no sender is built for the Omega, before 3A29 enters the app's match list.
- **The switch position changes everything.** *(v3: PlayStation position only; for the PC position see V3.0–V3.1.)* PC mode shows another product id and report, possibly a non-HID interface the Mac cannot read. O3 matches 3A29 only, so in PC mode the Omega is simply not seen, which is safe.
- **Shadow or the Windows VM may take the receiver off the Mac,** as they do with the Envision's. Parallels may also offer to grab the new 3A29. Omega 1 and 6 ask.
- **The sound output may move to the receiver** (interfaces 2–4 are audio), and G2/G4 may change that device's volume. Omega 1 asks; the audio interfaces are left alone.
- **250 per second.** *(v3: PlayStation position only; for the PC position see V3.0–V3.1.)* About 1.5 ms more input age on average than the Envision, about 3 ms worst case, whatever GDHub does. A receiver that repeats reports while the controller is off also wakes the engine 250 times a second; the reader does almost nothing then, and O3 measures the cost.
- **The O5 rename** touches 26 source files and 23 test files. It is its own mechanical commit with no visible change.
- **Copied positions may not fit the Omega's pictures.** The owner then moves zones in Edit layout. The 18 links copy safely.
- **Shared profiles surprise.** A remap of A also changes Cross, and the shared file holds both controllers' choices. It is the owner's choice, and mockup B says it on screen.
- **A rollback loses Omega remaps** from O7 on (the table under "Install and undo").
- **Picker numbers.** Each controller has its own list, so the Omega's rows move nothing. A row that later moves to "Every controller" renumbers the Envision rows after it; HANDOFF records the change.
- **Input Monitoring** may be asked for when the app (O1) or the engine (O3) opens a Game Pad. Believed not; both log the result, and a Terminal check does not prove it for the engine.
- **Apple may add 3A29 to GameController later.** A tap (O9) would then take that away.

## Questions for the owner

Short answers are fine, and you can always just type your own. They are asked a few at a time, when each is needed, not as one long list. Nothing a row already asks is asked again in chat.

**Before O1** (with the OK on this plan):

1. **May a listening row ask you to switch the Omega off and on?**
   - Yes / No / Something else / Not sure (then: no).
   - With "no", "Omega 4. Off, on, sleep and wake" waits, and the Omega cannot drive the game pad until it is run, because GDHub would not know when the controller is off.
2. **May a row ask you to open the faceplate and move the PlayStation/PC switch to PC and back?**
   - Yes / No / Later / Something else / Not sure (then: no).
3. **Test the USB-C cable in the first round?**
   - Yes / No / Later / Something else / Not sure (then: later).
4. **Picker numbers for the Omega's rows:** answered by the owner on mockup A v1 (12:48): each controller its own list, plus a group "Every controller" (see "Answers").

**After the listening rows, before O3** (with plan v3):

5. **Both receivers plugged in: who drives GDHub's one game pad?**
   - I plug in one at a time.
   - The one I last pressed something on.
   - The Envision always while it is on.
   - The Omega always while it is on.
   - I pick it in GDHub (a small picker; it is added to mockup A first).
   - Two players at once (needs a second pad and a driver change; not in this plan).
   - Something else / Not sure (then: last pressed).
6. **Profiles for the two controllers:**
   - One library: a game's profile works on whichever is in your hands, and a remap of A also changes Cross.
   - Separate libraries: the Omega starts with Default only and gets its own in O7.
   - One now, maybe separate later.
   - Something else / Not sure (then: one library).
7. *(Only if 6 is "one" or "one now".)* **Until the Omega has its own drawing, may remaps for it be made on the Envision's drawing** at the same places? Yes / No, wait for its drawing / Something else / Not sure (then: yes).
8. *(Only if the PC position differs.)* **Which position will you play in?** PlayStation / PC / Both, GDHub follows the switch / Something else / Not sure.
9. **Names:**
   - PlayStation names on the drawing, and the Mapping menu says what games receive ("G1 → Y").
   - PlayStation names everywhere ("G1 → Triangle").
   - Xbox names everywhere.
   - Something else / Not sure.
10. **In games the Omega will show Xbox buttons (A B X Y), because GDHub's pad is an Xbox pad.**
    - OK.
    - I want PlayStation buttons (a new pad identity: its own plan and a driver update).
    - It depends on the game.
    - Something else / Not sure (then: OK for now).
11. **If a game sees the Omega itself as well as GDHub's pad:**
    - Fine, I set it per game.
    - GDHub should try to hide the Omega (deep, risky, its own plan).
    - GDHub publishes no pad for the Omega there.
    - Something else / Not sure (then: decide after you have played).
12. **The Omega's Profile button.** You said the app owns profiles and the controller's own profile is to be ignored. On the Omega GDHub cannot yet stop the button stepping the controller's own three profiles (that needs the vendor channel, O10). If GDHub also acted on it now, one press would step both: the controller's profile, which can change what the paddles send, and GDHub's.
    - GDHub ignores the button until it can own it (O10).
    - GDHub steps its own profiles on it now too, and I accept the double step (only if Omega 2 shows GDHub can see the button).
    - Something else / Not sure (then: ignore until O10).

**With mockup B, before O7:**

13. **The four pictures:**
    - SCUF's official renders, as for the Envision, in the public repository / My own photos / A plain outline / Something else / Not sure.
    - Which Omega you have: Black / Another colour or livery (type it) / Mecha / Something else / Not sure.
14. **The first drawing:** Copy my Envision layout, then I adjust / Start clean, every button waits in the zone list / Something else / Not sure.
15. **Names of the extras:** P1–P4 and S1/S2 as SCUF calls them / As on my Envision (paddle outer and inner, SAX left and right) / Side left and right / Something else / Not sure.
16. **The touchpad click sends:** Nothing / View / Guide / A key I pick / Also touch as a mouse (a later step) / Something else / Not sure (then: nothing).
17. **The Omega's files in a `devices/omega` folder beside your Envision files:** OK / Another place (type it) / Something else / Not sure (then: OK).

**Before O8, if the G-keys turn out to be remappable:**

18. **G2, G3 and G4 keep changing the volume and the mic, whatever GDHub maps them to:**
    - Offer them anyway; I accept the volume change too.
    - Don't offer G2–G4 for remapping on the Omega (hidden).
    - Wait for the vendor channel (O10) and offer them then.
    - Something else / Not sure (then: don't offer).

**After you have played:**

19. **The driver path for the Omega.** Your direction since 2026-11-09 is that the driver drives the pad; the App path is what runs until then. When?
    - Now, as its own driver update.
    - In one update with the pending remap step 2.
    - Later; the App path meanwhile.
    - Something else / Not sure (then: later).
20. **Next for the Omega:** Lights / Battery and the turn-off timer / G-keys and Profile handled by GDHub / Nothing more / Something else / Not sure.

## Answers

- **2026-12-05 12:57: "apprall"** — plan v2 and mockup A v2 approved; work proceeds through O1 and stops at O2 for the owner's sittings (the Status section says what "apprall" covers). Questions 1–3 stay open in chat and are asked inside their rows.
- **2026-12-05 12:46, on mockup A v1's sidebar:** "Isn't should second controller". The Omega is listed as a second controller from O1, with a page of its own (no drawing until O7). Applied in §7, §8, the ledger and mockup A v2.
- **2026-12-05 12:48, on mockup A v1's picker:** "This split into generic which will be visible to all devices, and spesific to device which will be visible. Otherwise this lis is getting clunky". The picker shows the selected controller's rows, then "Every controller", then local rows; each controller's list is numbered from 1. This answers question 4. Applied in §8, "Templates" and mockup A v2.
- **2026-12-05 15:11:** "it should re-use layout, I mean something can be re-used". The Omega's page reuses the Envision page's layout (fix 4395e55, after the window lost its top during "Omega 2").
- **2026-12-05 15:13:** "These are pictures you can get. Just need to clean up" (SCUF's quick-start-guide page). Answers question 13's source: SCUF's pictures, cleaned (commit a644371, docs/layout/omega/).
- **2026-12-05 15:48:** "So you why we need picture with labels, at least I would know what button I need press". The Omega's drawing comes forward from O7 into O2: its page shows the cleaned pictures with labels copied from the Envision layout, and a listening step lights the button it asks for (mockup B v1, docs/mockups/omega-drawing.html, for the owner's OK).
- **2026-12-05 19:42–19:43:** after the PC-position run of Omega 8 showed nothing on the HID interfaces for G3/G1/G5/Profile, the owner: "I tried but it didn't work … it will read but something you are not capturing"; asked whether GDHub may open the controller's Xbox-protocol (XInput) interface 5 to listen while a row runs: **"yes, build it"**. This is the owner's word for one exception to safety rule 1's "every open is non-exclusive": listening rows may open a USB interface that no driver and no other program holds (interface 5, class 255/93/1) and read its IN endpoint only. Still nothing is sent: no OUT endpoint, no control request. If the controller turns out to need a start message before it reports, that is asked separately.
- **2026-12-05 16:01, on mockup B v1:** "You missed the touchpad zone. It have couple physical clicks". The touchpad gets one zone and one label per physical click (left half and right half until the listening rows show otherwise), and "Omega 2" gets one listening step per click. Mockup B v2.
- **2026-12-05 20:52:** "Make togable inptu windows where I can signal changes when i press … I notice only in test appears" (the Omega's signals showed only inside a listening row). Mockup C (docs/mockups/omega-input-monitor.html): the Envision page's "Show input monitor" toggle on every listed controller's page (only while GDHub ▸ Developer is ticked), with the sources read, what is held now, the raw packet, a newest-first log of every change, the drawing lit orange (the signal's button filled, the buttons that send the same signal dashed), and an "own window" switch (Developer ▸ Input monitor, ⌥⌘I).
- **2026-12-05 21:07, on mockup C:** **"Yes, build it"**, the XInput read included (the first of the mockup's answers). Safety rule 1's exception is widened to the monitor (see there).
- **2026-12-05 ~20:45, the G-keys:** "I remaped G1-G5 to 1-5 on mobile app. and it works" — in SCUF's phone app the owner set G1–G5 to the keyboard keys 1, 2, 3, 4, 5 (their own setting, not the controller's default). In the PC position they arrive on the receiver's HID keyboard interface as a key list (report 1, 15 one-byte slots), which GDHub's decoder did not count as presses until the key-list change of 23:0x. 22:52, after the input monitor was committed without them: "you forgot what I remaped G1-G5 to keyboard number 1, 2, 3, 4, 5". The Omega's `signals` table names keys 1–5 (and keypad 1–5, until a run shows which digits the receiver sends) as G1–G5.
- **2026-12-06 00:02, on plan v3 (reviewed): "OK, apprall".** Plan v3 approved with the proposed answers: **V3-Q1** yes, the PC position first; **V3-Q6** yes, the engine may read the Omega's Xbox-protocol interface, and a digit is switched off only while GDHub maps that G-key (as the Envision's G2–G4); **V3-Q8** the game in front only switches GDHub's profiles on the Omega. "apprall" covers what v2's Status says (O2's remaining checks P3–P6, then O3–O8 and O11), stopping wherever the owner's hands are needed, at each mockup (mockup C v2 before the monitor's O3 code), at each question (V3-Q2, Q3, Q5 and v2's question 10 before the O3 code that needs them; V3-Q4 and V3-Q7 later) and before every install (asked). Never O9 or O10.
- **2026-12-07 17:34, on P3:** "Omega 4. Off, on, sleep and wake … This part is not important for me. We can do it later once I have time". P3 is deferred: the O3 code may be built without it, but **the O3 install still waits for P3** (its presence rule is what keeps a held button from staying held in GDHub's pad when the controller goes off or to sleep; v2's rule "cannot install without Omega 4's presence rule" stands). P4 (Omega 6) is still asked before O3's install.
- **2026-12-07 17:37, on v2's question 10 (Xbox buttons in games):** "you should make to PS buttons, because this is certified PS controller". **Answered: PlayStation buttons.** Found the same day (read only): GDHub's pad identity is data in the app (`Sources/GDHub/Output/VirtualPad/PadIdentity.swift`: vendor, product, descriptor and report builder, handed to the driver in the `DeviceSpec`), so a PlayStation identity can be **tried on the App path without a driver change**. Two things may need one: the driver answers every feature-report request with "unsupported" (`GDHubVirtualPad::getReport`, a D5 stub), and PlayStation pads are asked for feature reports (calibration, firmware) by some programs; and the Driver path builds Xbox reports in C in `Shared/`. So it becomes **its own plan** ("PlayStation pad identity"): what the Mac's Game Controllers, Steam, GeForce NOW and Shadow need, a Developer row that publishes the identity on the App path and asks what each place shows, then the owner's choice per controller; any driver change only on the owner's word (safety rule 2). V3-Q2, V3-Q3 and V3-Q5 are not answered yet.
- **2026-12-07 18:42–18:43, V3-Q2 (v2's question 6):** "One profile library for both controllers, it can't be one profile for both because different controller with extra functions"; then "I mean it can be one profile library but it must visivible only profiles created per controller". **Answered: one library, profiles per controller.** One place may hold every profile, but **each profile belongs to the controller it was created for, and a controller shows (and the engine applies) only its own profiles.** The Envision's existing profiles belong to the Envision. So the Envision's G1–G5 bindings do **not** carry over to the Omega: the Omega starts with its own Default (its factory mapping) and gets its own profiles when its files and Mapping mode exist (O5, O7). An earlier record of this answer (commit 56e8d4c, made in a turn the owner rewound) read it as "one profile for both" and is replaced by this one. V3-Q3 and V3-Q5 are still open.
- **2026-12-08 11:31:** "Focus only on Omega, this whole thing why I started" (after a PlayStation-pad test that needed the Envision). **The Omega comes first and only:** O3 (the Omega drives GDHub's pad in the PC position, G1–G5 working) is built next; the PlayStation pad's host check (PS plan PS2) runs with the Omega once O3 is in, never with the Envision. V3-Q3 and V3-Q5 take their stated defaults ("the controller last pressed drives"; the monitor gets a mirror from the engine) unless the owner says otherwise.
- **2026-12-08 11:43:** "Omega 4 is not important for me. Skip taht and I will finish in feature, but is nothign stop to complete rest make controller fucntional". **The owner lifts the install gate:** O3's slices install without P3 (Omega 4) and without P4 (Omega 6). v2's rule "cannot install without Omega 4's presence rule" is set aside on the owner's word. In its place a provisional guard: while any input is held, Xbox packets byte-for-byte identical for 5 s mean the Omega is treated as gone (neutral, keys let go), and the next differing packet brings it back (a live controller's stick bytes jitter even at rest). P3 and P4 stay on the list for later; P4's only effect if skipped: should another program hold interface 5, the engine logs that it could not open it.
- **2026-12-08 11:43, on P3:** "Omega 4 is not important for me. Skip that … make controller functional". **O3a is installed without P3.** The Omega's presence is the provisional rule of `XInputPresence`: active while accepted Xbox packets arrive, asleep after 250 ms without one, disconnected when the interface goes; and, so that a held button can never stay held if the receiver repeats its last packet after the controller goes off, **the frozen-stream guard**: while any input is held (a button, the hat, a G-key, a trigger above rest, a stick outside a small dead zone) and the accepted packets stay byte-for-byte identical for 5 s (`XInputPresence.frozenAfterNs`), the Omega is treated as off (the arbiter lets go: neutral, router reset, release; G-key bits cleared; one log line), and the first packet that differs brings it back. **P3 (Omega 4) will set the real rule later** and replaces this one.
- **2026-12-08 12:33:** "You are using an Xbox driver for a PlayStation-certified controller in PC mode. macOS know when is Playsation dirver or Xbox". The Omega's pad becomes a DualSense (PS plan, "The owner, 2026-12-08 12:33", PS5a); the Envision stays an Xbox pad.
- **2026-12-08 12:26:** "you can in PC mode as well, I tuned on Mobile Settings which allow" (the touchpad in the PC position, after a setting in SCUF's app). To be measured with "Omega 9. The touchpad's touch" again.
- **2026-12-08 13:05:** "Yes, G-key mapping". O5a (the Omega's own files; profiles per controller in one library) is being built; **mockup D** (`docs/mockups/omega-mapping.html`): Mapping mode on the Omega's page, outputs named the PlayStation way, G1–G5 with the full menu (a bound G key's digit is switched off), notes instead of menus for the paddles, side buttons, touchpad and Profile, the Omega's own profiles on the chip. **Approved 2026-12-08 13:09: "Yes, build it".** Built after O5a, together with O3b (the key silence for bound G-keys) and P2's check row.
- **2026-12-08 18:18:** "Paddles, side buttons and touchpad buttons are supposed to be included in remap." What GDHub sees today (protocol doc, Omega 2/3/9): in the PC position a paddle or side button arrives only as a copy of the button the controller's own profile gives it, and the touchpad click (either half) as Back, the same signal as Create; so the drawing has notes there (mockup D). The way to give each its own menu is V3-Q4: the owner gives the paddles and side buttons (and the touchpad, if SCUF's app allows) keyboard keys in SCUF's app as for G1-G5; a listening row (Omega 3) shows the keys; then they get G1-G5's treatment (full menu, the key switched off while mapped). The touchpad's halves need touch position (Omega 9 again with SCUF's "Mobile Settings" on). Asked the owner.
- **2026-12-08 18:32:** "Yes, I'll set keys" (V3-Q4: the owner gives the paddles and side buttons keys in SCUF's app). **Mockup D v2** (`docs/mockups/omega-mapping.html`, v1 in git history): a paddle, side button or the touchpad with a key of its own gets G1-G5's menu (the key switched off while mapped); without one, a note and **Learn its key…** (GDHub reads the next key from the Omega's keyboard channel that is not a G-key's, keeps it for the Omega, and says so; no new GDHub version when a key changes in SCUF's app); the touchpad's halves share one key in the PC position. Asks: build it?; an unmapped paddle with its own key types it, or nothing until mapped?
- **2026-12-08 18:35, on mockup D v2: "Yes, build it".** The second ask (an unmapped paddle with its own key) was not answered: it takes the G-key rule as its default, **it types its key** (as G1 types 1; the key is switched off only while GDHub maps that control, V3-Q6). Built as O7b.
- **2026-12-08 18:57, on mockup D v3 (the touchpad, after Omega 9 at 18:48 showed report 0x02's fingers and own click with "Mobile Settings" on): "Yes, build it".** Built as O7c (454947f) after O7b (3ea88e0); the touchpad left out of Learn. **Both installed 2026-12-08 20:09** (asked: "Install now"); backup `~/GDHub-rollback/pre-o7bc-1208-2007`; engine runs = 1 for 30 s, no crash report, the owner's files identical; the engine logged "touch report 2 decoded" and the page subscribed to the mirror. Not yet seen on the hardware: a learned paddle, a touch reaching a game, a touchpad half's pick.
- **2026-12-08 20:11 / 20:13:** "The touchpad should work as a mouse if I am touching it with one finger" / "Touchpad is supposed to work like a trackpad with having trackpad functions. This a reason why bought this controller because very helpfull to navaigate in games". **Mockup E** (`docs/mockups/omega-trackpad.html`): Touch per profile = Trackpad (default; one finger moves the pointer, a press clicks, press-and-slide drags, two fingers + press or two-finger tap = right click, tap to click, two-finger scroll in four directions, natural scrolling as the Mac's) / PlayStation touchpad (as O7c) / Off; a "Touch" label on the pad with its menu (pointer speed, tap, scroll, natural); the halves' "As the controller sends it" = left click in Trackpad. Asks: build it?; tap to click on or off to start?
- **2026-12-08 20:21 / 20:23:** "because we have working traskpad, we can even advance. Create touching zones. User can add zones. You need to add shifter. Example I press and hold side button it would activate those zones which I can touch with finger. Those zones acts like virtual buttons" / "We can call trackpad zones TrackPad Shifters. TrackPad Sifter can assigne to any button expcept trakpad buttons or zones". **Mockup E v2** (same file): any button except the touchpad's halves and zones can be a **TrackPad Shifter** (in its menu under Nothing; label ⇧▭); while held, the pad is that shifter's own zones (each with a button's full menu), else the trackpad; each shifter has its own zones, drawn in a zone editor (grid presets 2-9, add by dragging, delete, no overlap), saved in the profile; the last shifter pressed wins. Asks: build it?; tap to click on/off; a zone acts on touch or on a press; the zones on the Mac's screen while held; the shifter sends nothing by itself or its own pick too.
- **2026-12-08 20:26:** "Same, we can make Button Shifter Set 1 and 2. If I hold one button, shifter set 1 so it gives second-layer remapping, when I press example Button Shifter 1 button Y become second remap. That gives controller extra buttons which is amazing". **Mockup F** (`docs/mockups/omega-shifters.html`, on mockup D v3's drawing): Shifter ▸ in every Base menu (Button Shifter 1, Button Shifter 2, TrackPad Shifter; not the touchpad's halves or zones), one button per Button Shifter set; Base · Shift 1 · Shift 2 next to the profile chip; every control may have a pick per layer ("As in Base" otherwise), sticks included; saved in the profile; the held layer's picks shown on the drawing. Asks: build it?; both held: last wins or a fourth layer; the Envision too?
- **2026-12-08 20:28:** "Can you Shifter 3, 4, 5, 6, 7, 8". **Mockup F v2**: Button Shifter 1-8 (Shifter ▸ lists all eight with the button that has each), a Layer chip listing Base and only the Shift layers that have a shifter; two held = the last pressed (asked: or combined layers from pairs).
- **2026-12-08 20:30, on mockups E v2 and F v2: "Yes, build both".** The asks not answered take the defaults stated with them: tap to click **on**; a zone acts when the finger **touches** it (lets go on lift or slide-out); the zones **shown on the Mac's screen** while a TrackPad Shifter is held; a shifter **sends nothing** by itself; two Button Shifters held: **the last pressed** decides; **the Omega only** for now (the code generic, the Envision on the owner's word). Built in three slices, one after another: **O7d** the trackpad (Touch per profile), **O7e** Button Shifters 1-8 (layers), **O7f** TrackPad Shifters (zones, the zone editor, the on-screen strip).
- **O7d, O7e, O7f built (2026-12-08 21:44-22:50), the owner: "Wait for all three" (installed together).** Rollback: an older build ignores `Profile.touch`, `layers` and `zones` and drops `shifter:n` / `shifter:pad` picks; its next save of the library loses them (copy `envision-pro-profiles.json` aside first). To check first on the hardware: scroll direction (natural scrolling on both routes), pointer speed and tap timing (`TrackpadTuning`), the strip over a full-screen game. Side buttons and paddles can be shifters only after their keys are learned (O7b).
- **O7d, O7e and O7f installed 2026-12-08 23:07** (asked: "Install now"); backup `~/GDHub-rollback/pre-o7def-1208-2305`; engine runs = 1 for 30 s, no crash report, the owner's files identical; the engine logged the driver's keyboard and mouse up, "touch report 2 decoded", and the page subscribed to the mirror.
- **2026-12-09 00:20, the owner after trying the shifters in WoW:** "It works, but not all the time, when it comes to Shifter. The left-side button still uses the native button rather than Shifter. Not all the time, but it happens. Second Touch Zone Shifter layer buttons don't work, but they show on screen, which I love. Button Shifter as didn't work on Game, it use button but Shifter Button". Their WoW profile: the left side button (learned `c`) a TrackPad Shifter with four zones (keys), the outer-left paddle (learned `9`) Button Shifter 1 (△ → a key on layer 1). **Two causes, from the engine log and the code:** (1) **the frozen-stream guard** (`XInputPresence`, 5 s of identical packets with input held = "off") fired at 00:08:18 and 00:15:22/00:15:30 while the controller was on: the PC position sends all zeros at rest with no jitter, and a held side button or paddle changes no Xbox packet. The Omega then stayed "asleep" until a stick or face button moved (up to four minutes); meanwhile the key silence was off (the side button and paddle typed their own keys), key-list and touch changes were dropped, and the layers and zones were let go. The same guard would let go of any button, trigger or stick held still for 5 s in a game. The engine log shows that in the PC position a switch-off removes the Xbox interface at once (seven times on 2026-12-08, protocol doc "The PC position when the controller goes off"), so the guard protects against nothing here: **removed** (presence = active while packets arrive, asleep after 250 ms without one, disconnected when the interface goes). (2) **Mapping mode held every key back even with WoW in front** (the poster's editing-level gate, meant only to cover the front-app look's one-second gap); the strip still lit because it is the mirror's, and my test steps never said to press Done. **Narrowed:** the editing level holds keys back for 1.5 s after it is set; after that only GDHub in front (and a Developer run) does. Shared with the Envision's posted keys. Plus one log line saying why when a press is held back. Built as **O7g**.
- **O7g committed (6132543), 2026-12-09 00:40:** the guard removed, the editing level's grace 1.5 s, the hold-back log line; 3569 tests green, the build check passed. Not installed.
- **2026-12-09 00:32, the owner:** "this should work eihout open app". The shifters, layers and zones run in the engine, so they work with GDHub quit (the editing level ends with the app's connection); **the strip did not** (drawn by the app: the engine has no AppKit). **O7h:** a strip helper, `GDHub --strip`, AppKit with the accessory policy (no Dock icon, no menu, never activates; its only window the non-activating status-bar strip, never a layer-0 window, so it is never "GDHub in front"), started at login by its own LaunchAgent `com.rsugd.gdhub.strip` (the owner's new prefix), subscribed to a **zones-only** feed of the engine's mirror (no frames: the pad's hot path stays one nil check with only the helper subscribed), the zone set and the shifter's label carried by the engaged event (the helper reads none of the owner's files). In engine mode the app shows no strip of its own (never two). **Found while reviewing (measured with a throwaway probe app):** LaunchServices tells running apps apart by their executable file, so a helper running the app's own executable (or a hard link or symlink to it) takes the double-click on GDHub.app and the window never opens; a separate signed copy in `Contents/Helpers` does not. So the helper runs from `GDHub.app/Contents/Helpers/GDHub Strip`, a copy of the executable signed with the app's own identifier and team (the engine's peer check unchanged), about 32 MB more on disk. **Rollback:** an older build has no `--strip`; boot the strip agent out and remove its plist (`scripts/strip-agent.sh uninstall`) before installing one.
- **O7g and O7h installed 2026-12-09 01:14** (asked: "Install now"); backup `~/GDHub-rollback/pre-o7gh-1209-0112`; the engine and the strip helper each ran once for 35 s (runs = 1), no crash report, the owner's files identical. The log: the helper connected from `Contents/Helpers/GDHub Strip` as a peer that may not change the controller and subscribed to the Omega's zones only; GDHub opened as its own process beside the helper (the double-click works) and subscribed the page's input. Not yet tried on the hardware: a shifter held over 5 s, zone keys in WoW, the strip with GDHub quit.
- **2026-12-09 01:57, the owner after trying O7g and O7h on the hardware: "it worked without an issue".** The engine log agrees: the Omega stayed active from 01:20:58 on (no "asleep", the frozen guard gone), the key silence stayed armed with the side button's and paddles' keys switched off (two more learned controls bound at 01:35 joined it at once), and no press was held back. Confirmed on the hardware: Button Shifter and TrackPad Shifter held for long, zone keys reaching WoW, the strip from the helper.
- **2026-12-09 20:59–21:01, the owner on the Developer menu (shown only with the Envision selected):** "why those menu items are not on all controllers?" / "does it have a specific function for that controller? as example Edit Layout is not a specific function. Think about it" / "build it". **The rule:** the Developer and Layout menus act on the controller selected in the sidebar, the same items in the same order for every controller; only the **Controller** menu (the Envision's control-channel functions: let GDHub run the controller, turn off after, give back its settings) stays per controller, because those use something only that controller has. Developer mode, Edit layout and the Layout menu, Learn all (guided), Re-learn a control…, Hold a test key for 10 s and the Input monitor are not specific to a controller; they were hidden only because the menu code was wired to the Envision's object. Built as **O7i**: O7i-1 one Developer menu for the selected controller; O7i-2 Learn all (guided) and Re-learn a control… for a listed controller (the Omega: the keys of its 4 paddles and 2 side buttons, walked one after another); O7i-3 Edit layout and the Layout menu for every controller (the editing model moved out of the Envision's device, each controller's own layout file), designed before it is built. **O7i-3 design (2026-12-09 21:10, read-only design pass):** five slices, each shippable with the suite green. **S1** a device-neutral `EditableLayout` model moved out of `EnvisionProDevice` (layout state, autosave, undo, the edit session, label and zone edits; the three `+Zone*` extensions move with it), the Envision keeping every call through one-line forwarders and its file byte for byte; fixes `LayoutStore.writePreEditSnapshot` not creating its folder on a fresh `devices/<id>/`. **S2** the editing views (callout editing, edit bar, zone edit layer and bars) retyped to the model and split out of `ControllerView.swift`, no visible change. **S3** a listed controller reads and writes its own layout (`devices/<id>/layout.json`, the bundled drawing as the start, 40 rotating backups, crash recovery at launch); the drawing, zones geometry and mapping layer follow an edit. **S4** the listed page editable (the Envision's editing views mounted in `LayoutDrawing`), the way out at the top, Mapping / Profiles / Developer / Re-learn / Edit layout excluding each other through `ModeGate` (**mockup first**, rule 10). **S5** the Layout menu, Undo and Developer ▸ Edit layout acting on the selected controller; leaving a listed page locks its edit. Open for the owner at the mockup: the Envision's Done / Cancel stays at the bottom (its page unchanged) unless he wants both at the top.
- **O7i-1/2 (a3520cc) and O7j (ffdae07) installed 2026-12-09 21:35** (asked: "Install now"); the backup holds the owner's data only (`~/GDHub-rollback/pre-o7ij-1209-2134`, no app copy, the one-copy rule); the engine and the strip helper each ran once for 35 s, no crash report, the owner's files identical, one `GDHub.app` on the Mac (the build left none). Not yet tried: the Omega's Developer menu, Learn all, Re-learn, and the `shift:` lines from real play (the controller was off).
- **2026-12-09 21:48–21:54, the owner on views and the window layout:** "view split always supposed to be same between game controller group, I mean windows layout not the image itself" / "Also add Front and Back views, because some controller have that. Not current we have" / "by default you show all views. Like was in Envision Pro, Front and Back we didn't have views only those views if controller have it" / "Currently we have Top and Bottom. We never had Front and Back because it didn't needed." **Decided:** (1) GDHub's views are renamed in every word the owner sees: today's "Front" (the face seen from above) is **Top**, today's "Back" (the underside with the paddles) is **Bottom**; the files keep their stored names. (2) Two new optional views, **Front** (the edge with the triggers and bumpers) and **Back** (the edge facing the player), shown with their tabs only for a controller whose description has pictures for them. (3) **One window layout for every game controller:** which views exist and where they sit (columns, order, spacing) is one shared setting, and moving a view in Edit layout on any controller's page changes it for all; each controller keeps its own pictures, label places and zones (whether label gutters are shared: asked with mockup G). (4) All views shown by default (the All tab), as on the Envision's page. Part of O7i-3: mockup G updated with these before S4 is built.
- **2026-12-09 22:14, on mockups G (`docs/mockups/omega-edit-layout.html`) and H (`docs/mockups/omega-input-monitor-record.html`): "Yes, build both".** The questions not answered take their first option: **G** the Envision's Done / Cancel move to the top as on the Omega (both pages the same); shared between controllers = the views' arrangement (`viewColumns`, what moving a view changes), while labels, leaders, label gutters and zones stay each controller's. **H** recordings saved in Documents ▸ GDHub Recordings (Show in Finder after each); plain text; no raw report bytes; no stick movement (as the monitor shows today); Record on every controller's Input monitor (the Omega's and the Envision's). Built as O7i-3 S3 (the Omega's own layout file, the views renamed Top / Bottom, the optional Front / Back edge views, the shared window layout), then S4 (the Omega's page editable, Done / Cancel at the top on both pages) and S5 (the menus); and **O7k**: Record in the Input monitor.
- **O7k (9ef2c5b), O7i-3 S1 (928357c), S2 (f5ce342), S3 (23758c1), S4 + S5 (a0b18b9) built and on main (2026-12-09 22:35-23:20)**, and a fix found on the way (a77fa6b): "Restore layout from backup" during Edit layout left the before-edit snapshot and a pending autosave, so the next start could put the old layout back over the restored one (already so on the Envision); a restore now ends the session as Done does. 3769 tests green, the build check passed. Not installed.
- **O7k and O7i-3 S1-S5 (with the restore fix) installed 2026-12-09 23:29** (asked: "Install now"); backup of the owner's data only `~/GDHub-rollback/pre-o7i3k-1209-2327`; the engine and the strip helper each ran once for 35 s, no crash report, the owner's files identical; one `GDHub.app`. The first start made `window-layout.json` from the Envision's arrangement (left side | top over bottom | right side): the pages look as before. Seen on screen: the Omega's tabs All | Top | Bottom | Sides, the captions Top / Bottom, ● Record in the Input monitor. Not yet tried by the owner: Edit layout on the Omega, Record, the menus on the Omega.
- **2026-12-09 23:30 – 2026-12-10 00:24, "old values" found:** the owner: "same issue with shifter and mapping. Still time by time carries old values" / "Even general mapping without shifter have same problem" / "left side button always does both". The O7j shifter log and a 30-minute recording of GDHub's virtual pad (a read-only HID probe) showed **every one of 48 face-button presses left GDHub's pad exactly as the engine meant** (Base → pad buttons, Shift 2 → keys, no pad leak). The owner's own Input monitor recording (00:00:26) showed the cause on the receiver: its key list sends **phantom transitions** (a 2 ms "press"; a release and press 2 ms apart while held), which knock a held Button Shifter out for an instant (a button pressed then got its Base value) and make a mapped paddle key fire twice. Separately the left side button's SCUF key reaches the game in GeForce NOW although the Mac blocks it (TextEdit stayed empty): advised giving the paddles and side buttons keys no game uses in SCUF's app, then Learn all. **O7l** (1040e56): the key list cleaned up before the pad uses it (down after 10 ms stable, up after 30 ms stable), the mirror and the key silence keep the raw reports. **Installed 2026-12-10 08:12** (asked: "Install now"); data backup `~/GDHub-rollback/pre-o7l-1210-0811`; engine and strip helper ran once for 35 s, no crash report, the owner's files identical (window layout included), one `GDHub.app`.
- **2026-12-10 11:26, the owner (O7n):** "I remapped: Side buttons to F13-F14, Paddles to F15-F18, G1-G5 to F19-F23 in hardware." GDHub identified the paddles and side buttons by the key each sends (Learn) but G1–G5 were fixed in the description (keys 1–5; G2 and G4 also their factory Consumer volume keys), so with G1–G5 on F19–F23 GDHub no longer recognised its G-keys. **O7n:** G1–G5 are learnable like the others. The Omega's `learnableControls` lists `g1`…`g5` after the side buttons (each its own group; "a paddle, side button or G-key"); a G-key that is learnable is an own-function control on its own, and it keeps its place in the canonical frame (buttons 12–16), so it takes no button after the learnable groups' (`DeviceDescription.frameGroups`; the touchpad's buttons are where they were). A key learned for a G-key **replaces the description's default for that G-key** everywhere the G-key sources are used (`GKeySources.derive(from:learned:)`): the key-list decoder's G-key bit (the reader rebuilds its decoder when the file changes), the pad's list of keys the G-keys own (so the learned key is not reported to the mirror as a key nobody owns, and the digit it replaced is), the key silence (`KeyMute` switches off the learned key of a bound G-key, and owns every usage it may have written), the engine's own keys "as sent" (`OwnKeys`; a learned G2 or G4 is a plain key: no media rule, and the decoder no longer watches the Consumer report once both are learned), the unowned-key forwarder, the input mirror ("G3 down" for F21), the Input monitor's rows ("key F21 = G3") and the layers (a learned G-key is a Button Shifter or a layer pick like any other). A G-key with nothing learned keeps today's default (its digit, and the Consumer key of G2 and G4); a `learned-keys.json` without G-keys behaves exactly as before (same file, same version, ids `g1`…`g5` in `keys`). **Learn's clashes:** a key that is another control's learned key, or another G-key's current key (its learned key, else its digit), is refused with a plain message whenever a G-key is one of the two controls; a paddle or side button still moves a key to itself from another paddle or side button, as before. F21–F23 have no key code on a Mac and F20 is not in GDHub's key table, so a G-key on one of them types nothing "as sent" (it is mapped, or inert).
- **2026-12-10 09:02–09:09, the owner:** "Still the same issue. This GeeForce App is very good because it shows that the implementation still wrong. The app picks up bugs. IF we fix on this when it will work everywhere" / "somehow app ignores that". Found: the key silence (`UserKeyMapping` on the receiver's keyboard service) works for every Mac app that takes keys through macOS (TextEdit stayed empty), but programs that read the receiver's keyboard interface themselves (open now: macOS's window server — Apple's game-controller keyboard path —, SteelSeries GG and Engine) still get the paddles' and side buttons' own keys: in GeForce NOW a side button did its GDHub job **and** its own key. Separately the owner had set the left side button to `1` in SCUF's app, G1's key, so GDHub read it as G1 (each paddle and side button needs a key of its own, not 1–5, then Learn all). **The owner's word on safety rule 1's "no seize" (09:09): "Yes, engine first"** — GDHub's engine may open the receiver's keyboard interface (page 1 usage 6 of the PC-position receiver) **exclusively** so that nothing else receives its raw keys; GDHub then sends every key itself (the picks, and the controls' own keys where they are left as sent, the volume keys included). If macOS refuses the engine an exclusive open, the engine stays as today (non-exclusive and the key silence) and says so; the driver route (a tap like the Envision receiver's) is the next step and needs the owner's word for the driver. Built as **O7m**: `KeyListReader` opens exclusively first (`openKeyboard`: exclusive, then shared on any refusal, one notice, chosen again at every open; `isExclusive`, and `EngineDeviceStatus.keysExclusive` for the app); while exclusive the pad's key silence is not armed (an empty set), the router types the own key of every control left "as sent" (G1/G3/G5 their digits, G2/G4 their digit or, when the press arrived as the factory Consumer key, volume down/up as media keys, the learned controls their keys) in the layer in force, and a keyboard-page usage no control owns is sent as itself (`UnownedKeyForwarder`), all from the O7l debounce's effective state and through the poster's gates; the Input monitor shows the engine's mirror (with one note line) while the engine holds the interface. The press that takes the pad over from the other controller types nothing, as for a pick (the router's "held at takeover" rule); the next one does. **O7m (4448292) installed 2026-12-10 09:41** (asked: "Install now"); data backup `~/GDHub-rollback/pre-o7m-1210-0939`; engine and strip helper ran once for 35 s, no crash report, the owner's files identical. **Result: macOS refused the engine the exclusive open: "not privileged (0xe00002c1)"** — seizing a keyboard needs root; the engine fell back as designed (shared, the key silence armed: behaviour as before O7m). The interface is still read by the window server and SteelSeries GG / Engine. Next step needs the owner's word: take the interface below macOS's HID stack, in GDHub's driver (a tap like the Envision receiver's, the route the owner chose for the Envision on 2026-11-09), or a privileged helper. **10:45 fix (ff1870d) installed 10:49**: the engine no longer tries the exclusive open (shared only, as before O7m); its premise ("the shared open after the refusal gets no reports") is not proven — the engine also counted no key from 10:51 to 11:27 with the shared-only build, and the owner had remapped the extras in hardware meanwhile (receiver away 09:50–10:11). **11:26, the owner:** "I remapped: Side buttons to F13-F14, Paddles to F15-F18, G1-G5 to F19-F23 in hardware"; the owner's recording 11:27:46 shows every one of them once each, clean (F13 F14 side buttons, F15–F18 paddles, F19–F23 G1–G5). **11:17–11:29+**: the app's Input monitor held interface 5 (`UsbExclusiveOwner` = the app) after a re-enumeration, so the engine had no pad and dropped every key (keys=460 keys-dropped=460) → O7o. **11:31, the owner:** "I can['t] interact with Outer paddles on GDHub mapping. Also fix that" → "Nothing happens" (label and picture; an accessibility press opens the menu) → O7p. **O7n (b855314) + O7o (227a107) + O7p (aa7a3d8) installed 2026-12-10 12:49** (asked: "Install now"); data backup `~/GDHub-rollback/pre-o7nop-1210-1247`; engine and strip helper ran once for 35 s, no crash report, the owner's files identical, one GDHub.app; the engine drives the Omega (about 9,700 XInput packets per 10 s) with GDHub's window open. Waiting on the owner: Learn all (11 controls), the outer paddles' clicks in Mapping (O7p's cause is not proven), Dune's shifters in a game. **13:00–13:09, the owner's answers on the driver route** (Plans K and L, `omega-keys-driver-plan.md`, `omega-mapping-driver-plan.md`): "K1, then all of K and L"; engine gone → "Keep last mapping"; shifter race → "As today"; a second GDHub keyboard and mouse → "Yes, that's fine"; L3/L4 → "One update"; probe crash → "Yes, the probe only"; pointer and trackpad → "Driver too"; order → "Omega driver first". This is the owner's word for changes under `Dext/`, `Shared/` and project.yml's driver block **for Plans K and L**; every driver install is still asked first. **13:32, the owner:** "Learn all done, outer paddles work now" (O7p confirmed in the real app). `learned-keys.json` now: side buttons F13/F14, paddles outer left F15, inner left F16, inner right F17, outer right F18, G1–G5 F19–F23; the engine counts key reports again (keys=116, keys-dropped=0 at 13:31).
- **2026-12-10 23:06, K1b (nothing for the owner to do; no install):** K1's separate test driver could not be signed: it needed its own approval file, and Xcode's saved Apple login is rejected (the owner does not want to sign in again). GDHub's own driver already has an approval file valid until 2027-11-08 that allows USB for any vendor, so K1's checks **moved into GDHub's own driver**, as the first slice of K2's driver part: the same read-only claim of the receiver's interfaces 1 and 5, in a second driver process, off until the engine arms it, with a build that always declines as the rollback. The separate test driver is gone. The owner's crash word ("Yes, the probe only") was for that test driver, so the real driver has no way to crash itself on purpose, and Q15 (what a driver crash does) stays open. Built and compiled only: it is not installed, and every driver install is still asked first. Details: `omega-keys-driver-plan.md`, "K1b as built".
- **2026-12-11 07:34, "Install now" (K1b, driver build 26):** installed 07:44 by the takeover plan's U1–U7 after an independent pre-install review; macOS asked for no approval. Two driver processes run (the pad's and the keys test's). The engine drives the Omega as before and the owner's files are unchanged. The first status request of the keys test crashed the keys process once (a CPU-time call DriverKit forbids); macOS restarted it and the pad was not affected. Build 27 fixes it and is asked before install.
- **2026-12-11 11:13, "Install now" (driver build 27, the keys-test fix):** installed 11:16 by U1–U7; macOS asked for no approval. Both driver processes restarted on the new build; the keys test's status request no longer crashes. The engine runs steadily and the owner's files are unchanged. The Omega was off at the time (it had stopped at 07:54); I first read its receiver's 3A29 as the PlayStation position, which was wrong.
- **2026-12-11 12:05, the owner:** "it was always pn PC mode, but it was off I gues" / "it is connected". With the switch on PC the receiver shows **3A29 while the controller is off** and 3A2A once it links. At 12:05:54 the receiver came back as 3A2A; the engine on build 27 opened interface 5 and drives the pad (12:05:56). The keys driver was offered interfaces 1 and 5 and declined both (not armed), and Apple's driver and the engine took them as before (Plan K's Q4: yes).
- **2026-12-11 12:15–12:36, the owner's run of "Driver probe: who gets the receiver's keys":** "how long I need to wait?", "it looks like it doesn't do anything controller buttons", "I can't finish test in that case", "Where I suppose to answer if I can't move forward this test as well", "done". The listen steps after the claim waited for reports only the driver got (my template's fault); the owner skipped them and answered the questions. Result: GDHub's driver claimed the receiver's keyboard and pad channels at the link and held them 24 minutes; nothing reached the Mac, GeForce NOW or GDHub's mapping; one off/on after the disarm gave everything back ("Back as it was"). Plan K's K1 is done; K2 next. On SteelSeries the owner said "Why SteelSeries is here? This controller is not related to SteelSeries"; the step is removed.
- **2026-12-11 14:19, the owner on Plan K's K2 slices and the keys-status mockup:** "Go as recommended". K2 takes only the receiver's keyboard channel (the pad stays on the engine until Plan L's L3); the keys driver aims at 4 % of one core; an arm is a 10-second lease; Mac sleep is handled; the new row is "Omega 12. Keys only through GDHub"; the status texts are the mockup's. K2a starts.
- **2026-12-11 17:12, "Install now" (K2, driver build 28):** installed 17:15 by U1–U7, with the old keys driver ended first by the old app; macOS asked for no approval. Both driver processes are new; the engine connected to build 28 and drives the Omega as before, with the keys shared (the switch is off by default). Your files are unchanged. Next: "1. Full check" with the Envision, then "Omega 12. Keys only through GDHub".
- **2026-12-09 20:47–20:51, the owner:** "We should keep only one copy" / "even not a copy but app" / "only app I want to see" / "make sure you don't as to leant buttons for every new profile". 35 extra `GDHub.app` copies (30 install backups, 5 build products) moved to the Trash; installs back up the owner's data only, a rollback rebuilds from the commit; `build-xcode.sh` leaves no built copy; `bundle.sh` retired. Learned keys belong to the controller, never a profile: two tests pin that a new, empty profile needs nothing learned again (5747fb6). What looked like "learn again" was an old backup copy (8 December, before Learn) that Spotlight opened at 19:27.
- **2026-12-08 13:08:** "we need to fix touchpad, not physical clicks but touching and mowing finger". With the owner's SCUF-app setting on (12:26), the touchpad's touch is to be measured again ("Omega 9. The touchpad's touch"); if it arrives, GDHub forwards the finger's position to the DualSense pad's touchpad (its two touch points), so games and Steam get touch and swipes. Its own small plan step after the measurement.
- **2026-12-05 12:56, on mockup A v2's picker section:** "If the current window is active, why do I see both in Developer? it will confuse". Developer mode gets no controller switch: the picker follows the controller selected on the left and lists only its rows. Mockup A v2 draws the picker inside the window, chosen from the left side (its "Selected" switch was a mockup-only control and is gone).

## Results

### O7a, O3b and P2's row, built (2026-12-08; installed 15:37)

- **The owner, 16:18: "Mapping doesn't work"** (asked: no menu opened; the "helper" meant is the Envision's key-pick window). Two bugs, fixed in 4713388 with tests that failed first: (1) the drawing's Mapping values were made inside `DevObserved`'s closure, which SwiftUI cannot compare, so after the switch the labels stayed in the live style and a click opened nothing (a view-tab change redrew it); `ListedMappedDrawing` now observes the model itself. (2) **The Omega's first profile ("WoW", 16:16) wiped the library's folders** ("GM" and its two Envision profiles' places): its in-memory Default carried no folders, so `replacingView` read every folder as taken away. In-memory Defaults now carry the library's folders (app, engine, Envision) and `replacingView` removes only a folder the editing view had. The key-pick window was already the Envision's own (tests now pin it).
- **Installed 16:43** (asked: "Install and restore"). Backup `~/GDHub-rollback/pre-o7afix-1208-1642`. The folder "GM" and its two profiles' places put back from `profile-backups/` (the file from just before the 16:16 save); everything else in the library unchanged (the Omega's Default and WoW kept). Engine runs = 1 for 30 s, no crash report; layout, mapping, hold, `dev-scripts/` and both profile state files identical. Checked in the app: switching to Mapping shows the Mapping labels and the button zones at once.

- **Installed 2026-12-08 15:37 together with O5a**, asked first (the owner: "Install now"). Backup `~/GDHub-rollback/pre-o7a-1208-1536` (app, `dev-scripts/`, `state/`, layout, mapping, profiles). No `*.before-edit.json` existed. The engine ran 30 s with runs = 1, state running, no crash report, the tap status connected; layout, mapping, profiles, `state/controller-hold.json` and `dev-scripts/` identical; `profiles-state.json` the same meaning. The new engine made an empty `devices/omega/` and nothing else. At the install the receiver reported 3A29 (PlayStation position, or no controller linked) and the engine logged "omega: disconnected", so the Omega's mapping and the key silence are not yet seen working on the hardware: next, the owner switches to PC, binds G1 in Mapping mode and runs Omega 10.

- **Mapping mode on the Omega's page** (mockup D, approved 13:09): the Envision's own menu, labels and profile screens reused through three small protocols (`RemapHosting`, `ProfilesHosting`, `ProfileSwitchingSource`), so the Envision's page is the same code with the same results. Which controls get a menu or a note comes from the description (`signals`, `ownFunctionControls`), the names from the pad identity (`PadButtonNames`), the G-keys' own key from the signal rows. The Omega's stick has the Envision's stick menu (a stick cannot take a pad button).
- **A G-key with a key of its own** (`ownFunctionControls`): any pick, Nothing included, is stored in the Omega's active profile (it means "mapped", so its digit is off); "As the controller sends it" removes the entry. The Envision's G2–G4 rule is unchanged.
- **The engine** shares one editing level between both switchers, switches the Omega's profile on `selectDeviceProfile`, tells the app each controller's own active profile and the app in front (`EngineDeviceStatus`), and watches the Omega's mapping file.
- **O3b, `KeyMute`** as V3.3 says; **P2's row** is Omega 10 ("Keys 1–5 switched off for G1 (changes a Mac setting; not listen-only)"): engine ops `keyMute`/`keyMuteEnd` over `keyMuteProbe`, a text box that holds focus, every ask listing every outcome; cleared on Stop, Back past its step, the run's end, the app closing and the connection ending.

### O1 result (2026-12-05)

- Built in six commits, one implementer at a time: 1e4bb10 (commit scan, hidcap arguments, serial redaction, readers refuse other devices), 56bce66 (every registered controller in the sidebar; the Omega listed from `omega-device.json`; a registry-only USB watch), fc56af3 (templates per controller; the picker lists the selected controller only; Developer mode on a listed controller's page), 05e0915 (listening runs: descriptor parser, `DevRawTap`, `DevUSBWatcher`, the `listen` step, `usbDevice` header block, safety source scans), e3a48c6 (the Omega's rows 1–7), 61cbbe5 (`raw-survey.py`, the descriptor in the header, the run format documented).
- Tests: Swift 2438 → 2573, Python 202 → 247, all green before the install.
- Installed 14:38 with `--same-build` (driver 25 untouched; `Xcode/dext-source.hash` 25). Before: the owner's files and the app copied to `~/GDHub-rollback/pre-omega-O1-1205-1431/`; no before-edit file. After: layout, mapping, profiles, `state/controller-hold.json` and `dev-scripts/` byte-identical; `profiles-state.json` the same; the engine one run, running, no new crash report after 30 s; tap status connected (driver 25), armed SHADOW as after any engine start (it read INERT before the restart; O1 changed no engine code), no latch.
- Seen running by the assistant: the engine and the install checks. **Not seen on screen by the assistant:** the sidebar with the Omega, its page, its Developer mode and the listening rows; the real tap and USB watcher have only run in tests. The owner's first sitting (Omega 1) is their first real run.
- Questions 1–3 ("Before O1") stay open in chat; Omega 4, 5 and 7 ask for consent inside the row.

### O7o: the engine always gets the game pad back; the Input monitor never takes it from the engine (2026-12-10)

**Measured (engine log 2026-12-10):** at 11:17:23 the receiver re-enumerated (controller off, on). At 11:17:51 the engine's IOUSBHost open of interface 5 (Xbox protocol, class 255/93/1, PC position 1B1C:3A2A) failed with "Failed to create IOUSBHostInterface (IOUSBHostErrorDomain -536870199)"; `ioreg` showed that `IOUSBHostInterface@5` had `UsbExclusiveOwner` = the GDHub **app** process, not the engine: the app's Developer Input monitor (`DevInputMonitor` → `DevUSBInterfaceTap`, the description's `usbInterfaces` 255/93/1) had opened it first while the monitor was showing. From 11:17 to 11:29 and beyond the engine had no pad ("SCUF Omega: disconnected", keys=460 keys-dropped=460, no mapping, no layers). An interface has one holder; the two programs raced for it, and the app won and kept it.

**Built (O7o):** (1) *Engine:* a refused open of the pad interface (any reason, the exclusive owner included) is tried again every 1.5 s (`XInputInterfaceReader.refusedRetryNs`, no longer the 0.5 to 5 s ladder, which stays for a read that ended) for as long as the interface is known, the engine is not stopping, and no Developer listening row has leased it (the lease yield is unchanged: a lease cancels the retry, taking it back starts it again); one log line for the first refusal (with `UsbExclusiveOwner` from the registry, a read-only property read: `XInputUSBBackend.exclusiveHolder`), then at most one a minute ("interface 5 still held by X (n tries); retrying"). It stops on device gone, engine stop, or a new service (a new streak). The backend's look at a device that shows no interface yet now repeats every 1.5 s while the device is registered (it was one more look, then never). (2) *Status:* `EngineDeviceStatus.padWanted` (additive; nil from an older engine) is `XInputInterfaceReader.wantsInterface`: the reader runs, the receiver showed the matching interface with a layout the engine decodes, and no row has leased it; it stays true while the open is being refused, so the monitor yields to an engine that has not got the interface yet. (3) *App:* while `padWanted` is true **and** the engine link is up **and** the page has an engine mirror (`ListedDevice.applyEnginePad`), `DevInputMonitor.setEngineReadsPad(true)` closes the monitor's own USB tap first (the interface is given back before anything else changes), takes the pad lines (buttons, D-pad, triggers past half; a stick is no line, as with the tap) from the engine's input mirror with one note line ("The game pad's interface is read by GDHub's engine; the monitor does not open it"), and makes no USB tap at all while it runs that way; when the engine stops wanting the interface (a Developer row, the receiver gone, the engine stopped or its link lost) the monitor opens its own tap again; with no engine it behaves as before. The Developer run path (a listening row asks the engine to yield, and the monitor is stopped in Developer mode) is unchanged. Tests: `XInputInterfaceReaderTests`, `DevInputMonitorEnginePadTests`. Not installed.

### During O2 (2026-12-05)

- **The PC position** was found in the first sitting (receiver 3A2A, the game pad on an XInput interface macOS cannot read); the owner moved the switch to PlayStation. Protocol doc updated.
- **Window fix** (4395e55, installed 15:27): the Omega page forced the window taller than the screen once a step's "seen" list filled; it now reuses the Envision page's layout.
- **The Omega's drawing** (1c9ddfd, mockup B v2) and the **listening-tap handle fix** (5aaa497) installed 16:38, app-only, driver 25: files equal to their copies, engine steady, no crash report, nothing written to the data folder for the Omega, no handle left on the receiver. Seen on screen by the assistant: the Omega page with its four pictures and labels. Not yet seen: a step's button lit during a run (the owner's next run).
- Results so far: Omega 1 complete (protocol doc); Omega 2 recorded to step 19 of 53 (D-pad, face buttons, L1/R1, L2/R2 digital bits, L3/R3, as Sony's layout); its rerun on the new build (54 steps, two touchpad steps) is next.
- **Omega 2 complete (16:42, 54 steps):** every standard control as Sony's layout; the touchpad's two clicks are one bit (the side shows in the touch position); **paddles copy ✕ □ △ ○, side buttons copy L1/R1, G1–G5 and Profile send nothing.** The O2 gate is reached: no own bits in the PlayStation position. Before the owner chooses (Risks: PC position, cable, accept, or set the paddles on the controller), "Omega 7. By USB-C cable" is the run that can show whether the cable identity gives the extras their own buttons (Apple's model of 1B1C:3A28 does). The leak fix was confirmed live: no handle left on the receiver after the run.
- **Omega 8 (G-keys and Profile, 17:35):** no HID report and no change of the receiver's output volume for G1–G5 or Profile (no headset on the controller); Profile changes only the light. In the PlayStation position the G-keys and Profile act inside the controller. Gap: the receiver's input (mic) device was not watched; G3 untested on the Mac side.
- **Omega 7 (cable, 18:41, after the USB-watch fix fc64276):** the cable in the PlayStation position is 1B1C:3A27 "SCUF OMEGA WIRELESS CONTROLLER" with the receiver's exact descriptor: no own bits for the extras. Next lead: the cable in the PC position, likely 3A28 (Apple's model lists every extra as its own button).
- **PC position by cable (read-only, 18:45):** 1B1C:3A28, game pad on XInput interface 5 (no driver; GameController lists nothing). **Bluetooth:** the Mac does not find the Omega in pairing mode (SCUF: Bluetooth play is for phones). **Firmware update (19:09):** the receiver and its descriptors unchanged.
- **Omega 8 in the PC position (19:17):** G4 and G2 send Consumer volume up/down on the receiver's HID keyboard interface (readable, separate keys); G3/G1/G5/Profile skipped. **Omega 8 again in the PC position with the XInput listener (20:23):** every channel recorded; G3/G1/G5/Profile send nothing anywhere (G2/G4 = volume keys). **Omega 2 in the PC position (20:29):** XInput carries every standard control (touchpad click = Back, as Create); paddles copy the D-pad and side buttons copy A/B in that profile; extra bytes never move. **The O2 gate is reached in every connection the Mac can read: the extras have no identity of their own.** The O2 gate stands for the owner: PlayStation position (game pad readable, extras copy, G-keys invisible) or PC position (G2/G4 readable, game pad needs an XInput reader: its own plan).
- **Listening fixes after Omega 2 in the PC position (built 20:55–21:43, committed 22:45):** the owner: "you software is buggy, in some instance I can see capture but software doesn't akwnoledge … probelm was with triger, side buttons and X". Two causes, both fixed: a listen step that waits for a press ignored a press made during the countdown (✕ and the left side button both arrive as XInput A, each pressed before Go), and XInput carries L2/R2 only as analogue bytes, so a pull never counted. Now a press during the countdown counts once the step has seen the pad at rest (as the Envision's record steps do; the attempt says "The press came before the step said Go and was counted."), and a trigger axis pulled past half is a press, released under a quarter (XInput LT/RT, HID Z/Rx/Ry/Rz, Accelerator, Brake; a report with its own trigger bit counts once).
- **The Developer input monitor (mockup C, built 21:50–22:45):** every listed controller with a `listen` block in its description gets the Envision's "Show input monitor" toggle under its drawing (only while GDHub ▸ Developer is ticked), and an own window (Developer ▸ Input monitor ⌥⌘I, in its own window ⇧⌥⌘I). It reads with the listening taps only while shown, the device's Developer mode is off and the receiver is there; it decodes with `DevListenRun` and names and lights signals from the description's `signals` table (per position: the signal's control filled orange, the controls that send the same signal dashed). The cable PlayStation id 0x3a27 joined the identities (role `cablePlayStation`). Installed after the owner's next sitting.
- **Omega 8 in the PC position (22:49, cut short at 23:01 by my install, which quit the app during the run):** G4, set to key 4 in SCUF's app, sends the top-row key 4 (usage 0x21) in the receiver keyboard interface's key list and no volume key. G1, G2, G3, G5 not reached. Since then an install asks the owner first.
- **Omega 8 in the PC position, complete (23:22):** with the owner's SCUF-app setting, G1–G5 send the top-row keys 1–5 (usages 0x1E–0x22) in the keyboard interface's key list, each counted as a press by the app of 35df7e5 (early presses too); Profile sends nothing on any channel (light only). **The G-keys now have an identity of their own in the PC position**; Profile, paddles and side buttons do not. The keypad rows of the Omega's `signals` table were dropped (measured: top-row digits).
- **P5 and P6 (2026-12-06):** Omega 3 in the PC position (00:43): G1–G5 send keys 1–5 in every own profile visited; the paddles' and side buttons' copies change with the controller's own profile (blue A X Y B / LB RB, red A ← → B / X Y, green ← ↑ ↓ → / A B). Omega 9 (01:09): the touchpad is one button (Back) in the PC position, no touch position, the pointer does not move. Left in O2: P3 (Omega 4) and P4 (Omega 6).
- **O3a installed 2026-12-08 12:13** (commit 9863563; app-only, driver build 25; rollback `~/GDHub-rollback/pre-o3a-1208-1212/`). Engine steady for 30 s, the owner's files equal to their copies. With the receiver in the PC position (12:22:38) the engine opened the keyboard interface (Input Monitoring granted; reports 1 and 3) and interface 5 ("open: success, IN endpoint 0x84, 32 bytes"), saw the Omega active, logged "pad driven by: omega", published `xbox-bt16-02e0` and stood the driver path down. About 1000 packets a second; 1510 packets of other types refused at the connection only, none after. P1 passed on the installed engine.
- **Omega 6 in the PC position (2026-12-08 11:39, stopped after step 4; before O3a):** System Settings ▸ Game Controllers listed nothing; **interface 5 was held by nobody** at every step, also with **Steam started** (registry record of the row). So Steam does not take the Omega's Xbox channel; Shadow and GeForce NOW were not reached (P4 partly answered).
- **O5a built 2026-12-08 13:33 (no visible change; installed with O7a):** `DeviceFiles` (the Envision's names literal; the Omega under `devices/omega/`), per-device layout and mapping stores (the 2026-11-10 incident reproduced both ways in tests: neither device's recovery touches the other's files), one profile library with an owner id per profile (written only for non-Envision profiles, so the Envision's file stays byte for byte; each controller its own view, active profile and state file `devices/omega/state/profiles-state.json`), the engine composing the Omega's own active profile and front-app switching per controller, `deviceID` in the in-flight file, no sender for a device without a control channel. **Rollback note:** an older build reads Omega-owned profiles as the Envision's and loses their owner at its next save (`profile-backups/` keeps the replaced file); before rolling back past the first Omega profile, copy `envision-pro-profiles.json` aside and put it back after rolling forward.

## Not in this plan

- Motion sensors and touch positions as inputs (unless question 16 asks for touch).
- A second virtual pad (two players).
- A PlayStation-style virtual pad: its own plan, `docs/plans/ps-pad-identity-plan.md` (question 10 answered 2026-12-07: PlayStation buttons).
- Rumble (the Omega has no motors).
- Bluetooth (SCUF: for phones).
- The receiver's audio interfaces: left alone.
- Hiding the Omega from games (question 11's second answer is its own plan).
- A frame wider than 19 buttons plus 13 extra bits.
- Building input tables from the HID descriptor automatically.
- Writing anything to the receiver itself.
- The RSUGD rename.

## Found while planning (not Omega; for the owner's decision)

- **This Mac's provisioning identifier is committed** in the public repository: `scripts/build-xcode.sh` line 26, and three places in `docs/plans/driverkit-dext-design.md`. Moving it to an untracked local file or an environment variable stops new copies; it stays in the git history unless the history is rewritten. Whether to rewrite is the owner's decision.
- **The owner's home path is committed** 12 times in `docs/plans/output-layer-findings.json` (found by `commit-scan.py --all` in O1a). The same history question as above.
- **A partial serial of the Envision controller is committed** in `docs/protocol/envision-pro-receiver.md` (line 85), the file the Omega's protocol doc is modelled on. The O0 scan covers it; removing it has the same history question.
- `docs/plans/remap-step2-plan.md` still calls its replacement "24 → 25". D8 used build 25, so its next one is 25 → 26.
- `docs/HANDOFF.md`'s "State of the Mac" still says driver build 24, and its "What is in flight" predates D8.

## Review answers (v1 → v2)

Four independent read-only reviews of v1 (2026-12-05): code truth, driver safety, the owner's rules, completeness. 82 findings: **0 blockers, 52 should-fix, 30 nits**; several were raised by more than one reviewer. Each was checked against the code, the other plans or this Mac before it was folded in. All 52 should-fix are applied, and every nit is applied or answered.

**Findings that were partly wrong, and what was done instead:**
- **D7** asked to correct "a tap takes interface 0 as soon as the new driver activates" to "at the next enumeration", citing assumption A10. A10 was **refuted** in the takeover plan's own results: new personalities are probed at once. v1's sentence stands, now with that citation. The rest of D7 is right and applied: the Omega's receiver may not re-enumerate on a controller power cycle, so U6, RB6 and the crash-loop defence use a receiver replug.
- **D5** asked that `bragi.swift` be made to refuse products other than 3A08/3A09. It already matches only those two (lines 26–27). It is kept that way, with a comment and a test; only `hidcap` gets VID/PID arguments.
- **C7** said the fixture would bring a `lights` array along. The fixture has none; the owner's current file has six. The script now reads a copy of the owner's current file first and drops `lights` either way. The 0.8455 front space in the fixture is confirmed and reset.
- **M4**'s battery byte position (52 or 53) is from Sony's layout and not verified here. It is recorded as a candidate; the summary of every byte 7–63 and Omega 4's charging step decide.
- **D13**'s claim that Steam writes to the Omega is plausible and not verified. It is carried as a risk, a consent line and a light check in Omega 6.
- **M1 / C10** cite the ready gate at different lines; the function is `readyGate`, `DevRunCore.swift:1201–1210`.

**Code truth (C)**

| # | Severity | Finding | Where it went |
|---|---|---|---|
| C1 | should-fix | The Envision's presence handler keeps acting on the shared pad | §4: the three calls move behind the arbiter; wake fans out; a meter per reader; O3 tests |
| C2 | should-fix | Only the sink's submit was gated; the router was not | §4 "The gate"; arbiter test |
| C3 | should-fix | "The sink goes neutral" does nothing while LIVE; echo reset only when parameters differ | §4 order, steps 2 and 3; the LIVE-hold test |
| C4 | should-fix | The list of hard-coded Envision tables was incomplete | §6 table; the C-core assertion in §2 and O3 |
| C5 | should-fix | A run takes its mapping and lights from the Envision device | §8 "From O3"; test under both library choices |
| C6 | should-fix | `HardwareDescription.files` already names the profiles file | §5: retired as a source; defaults removed |
| C7 | should-fix | The fixture's front gutter and the copied lights | §7 first drawing (partly wrong, see above) |
| C8 | should-fix | `cmp` of `state/` fails for normal reasons | "Install and undo", after-install steps 1 and 2 |
| C9 | should-fix | `DevRawTap` hard-codes SCUF ids; 3A27 has no source | §8: ids in the template's `match`; 3A27 dropped |
| C10 | nit | Four inexact references | §4 (limiter), §7 and "Checked against the code" (Controller menu, battery line), §8 (gate lines) |
| C11 | nit | Rename scope understated; the decoder not scanned | "Checked against the code", Risks, §2 item 2, O5 |
| C12 | nit | Tests and doc to touch only partly named | "Checked against the code"; §8 Docs; O1 |
| C13 | nit | More committed identifiers | "Found while planning"; safety rule 7 |
| C14 | nit | Questions missing outcomes | Every question has "Something else" and "Not sure" |
| C15 | nit | Raw rows and the input path; "no new data file" | §8 gates; safety rule 3 |

**Driver safety (D)**

| # | Severity | Finding | Where it went |
|---|---|---|---|
| D1 | should-fix | S5 on `main` would refuse every app-only Omega install | "Working beside the other plans"; Status |
| D2 | should-fix | The undo left the old engine running | "Install and undo", Undo steps 1–6 |
| D3 | should-fix | O3 not checked with the Envision plugged in | "Verification" lead paragraph and O3 row; §4 tests |
| D4 | should-fix | "No targets" does not stop the control's background traffic | §5 "No sender exists…"; §7 Resources; O5 test |
| D5 | should-fix | Source scans too narrow; the tools outside them | Safety rule 1; O1 repo test (partly wrong, see above) |
| D6 | should-fix | The driver path drops the presence rule | §9 "Presence inside the driver" |
| D7 | should-fix | The swap assumes the Envision's re-enumeration | §9 "The swap" (partly wrong, see above) |
| D8 | should-fix | One tap slot; terminate reaches only one tap | §9 "Tap and registry"; the rollback drill |
| D9 | should-fix | Generated personalities escape the build hash | §9 project.yml and `build-xcode.sh` bullets |
| D10 | should-fix | Who competes for interface 0 (A14) | §9 "Who else competes"; "What we know" (score 1201) |
| D11 | should-fix | Other programs hold the receiver open | "What we know"; §8 run header; §10 step 1 |
| D12 | should-fix | The first vendor frames were guessed | §10 steps 0–2, 5, 6 |
| D13 | should-fix | Omega 6 may make Steam write to the Omega | Omega 6; "What we know"; Risks; safety rule 1 |
| D14 | should-fix | Router gating and release scope | As C1 and C2 |
| D15 | should-fix | U5's reason, and the rollback fixes left out | §9 "The swap" |
| D16 | nit | Churn of the driver path under quick switching | §4 "No churn"; the 50-switch test; Omega 11 |
| D17 | nit | Echo reset | §4 order, step 3 |
| D18 | nit | No off switch for the Omega's reader | §4 `disabledDevices`; "Install and undo"; Risks |
| D19 | nit | The profiles-name fallback | §5, as C6 |
| D20 | nit | The identifier stays in git history | "Found while planning" |

**The owner's rules (R)**

| # | Severity | Finding | Where it went |
|---|---|---|---|
| R1 | should-fix | No approval step for the plan itself | Status; O0 and O2 exits; safety rule 12 |
| R2 | should-fix | Gaps in the consent model | Questions 1–3 split, "Not sure" means no; (c) dropped; Omega 4, 5, 7 gated with the in-row consent ask; O3's dependence on Omega 4 |
| R3 | should-fix | Too many questions before O1; asked twice | "Before O1" is four questions; switch positions and the unit's history moved into Omega 1; 5–7 moved to plan v3 |
| R4 | should-fix | Answer lists incomplete or doubled | Every question and "Answer lists" |
| R5 | should-fix | Template asks missing outcomes | "Answer lists", Omega 2, 3, 4, 6 |
| R6 | should-fix | Omega 2's Profile press is never put back | Omega 2's opening and ending; safety rule 6 |
| R7 | should-fix | The Envision checked on hardware only at O5 | "Verification" lead paragraph; hands column of O3, O5, O7, O8 |
| R8 | should-fix | "Never touched" against a shared profiles file; rollback loss; copy list | "What changes" (O5–O7); the rollback table; the copy and compare lists |
| R9 | should-fix | G2–G4's fixed volume against "if mapped, it is mapped" | "What changes"; Risks; question 18; mockup B item 4 |
| R10 | should-fix | Two recorded decisions not built on | Why; §9's opening; questions 12 and 19; the Risks option order |
| R11 | should-fix | The listening tool hard-codes the Omega | §8 (generic tool, `match` data, `raw-survey.py`); safety rule 11 |
| R12 | should-fix | Visible changes without a mockup | Mockup A items 2–5; mockup B items 3 and 6 and its re-approval for O8–O10 |
| R13 | should-fix | The scan was a word search | Safety rule 7 |
| R14 | should-fix | Interleaving with other installs | "Working beside the other plans" |
| R15 | nit | Input Monitoring first arises in O1 | O1's hands column; §4; Risks |
| R16 | nit | Mockup A's source and longest content | §8 "Screen change" |
| R17 | nit | Rows named by number alone | Number and title wherever the owner reads it |
| R18 | nit | The owner's own template moves | "What changes", first block |
| R19 | nit | "No new data file" | Safety rule 3 |
| R20 | nit | Interface 4's readers keep a hard-coded id | §4 list; O5 |
| R21 | nit | Trigger switches presupposed; the browser page not named | Omega 2 and its answer list; Omega 6 |
| R22 | nit | When the progress line counts this ledger | Status |
| R23 | nit | The plan's file name; new defaults keys | Status; §4 "New saved settings" |

**Completeness (M)**

| # | Severity | Finding | Where it went |
|---|---|---|---|
| M1 | should-fix | The gates and the power step cannot run the off/on rows | §8 "Gates for raw rows"; Omega 4; the O1 test |
| M2 | should-fix | Presence wiring, wake, and no start rule | §4 arbiter (as C1) and the start rule; O3 tests |
| M3 | should-fix | Nothing pins the driver during a run | §4 "Developer runs pin the driver"; Omega 11 |
| M4 | should-fix | Battery never looked for | §1 `input.status`; §7; §8 summary; Omega 4 (position unverified, see above) |
| M5 | should-fix | Identity discovery closed-ended and HID-only | §8 USB-level watcher |
| M6 | should-fix | No guard against a changed layout | §1 "The layout guard"; Risks |
| M7 | should-fix | Three questions asked too late | Question 4 before O1; question 9 before O3; the picker in mockup A |
| M8 | should-fix | The pad's identity never asked | Question 10; "What changes"; "Not in this plan" |
| M9 | should-fix | Judge rules tuned for 1 kHz; Omega 12 had no gate | §1 `reportIntervalUs`; §8 "From O3"; Omega 12 |
| M10 | should-fix | Two things the owner will notice were missing | "What changes" (O3–O4 block) |
| M11 | should-fix | Source scan too narrow | As D5 |
| M12 | should-fix | Docs missing or late | §8 Docs; O0; "Phases" closing line; Status |
| M13 | should-fix | Presence table lacked two cases | §3 `changeOnly` and the listed options |
| M14 | should-fix | Hard-coded tables, and the Python readers | §6 table |
| M15 | nit | Raw record size; the `receiver` key | §8 raw record step |
| M16 | nit | A Terminal check does not prove the engine's access | §4 "Two checks" |
| M17 | nit | The audio interfaces | Omega 1 and 2; Risks; "Not in this plan" |
| M18 | nit | Presupposed cases in Omega 2, 4, 7 and question 1 | Rows and "Answer lists" (trigger switches, how to switch off, the 12-minute cap, the charging cable, Bluetooth, any other button) |
| M19 | nit | SDL matching can be predicted with no hands | Run today; "What we know"; Risks |
| M20 | nit | Questions 2, 3 and 7 | Questions 1–3 and 7 |
| M21 | nit | O8–O10 had no mockup step | §7 mockup B; the ledger |
| M22 | nit | O5 against S5 and P7 | "Working beside the other plans" |
| M23 | nit | Parallels | Risks; Omega 1 |
| M24 | nit | The cost of a receiver that never goes quiet | §3; O3's no-hands check |