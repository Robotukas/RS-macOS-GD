# PlayStation pad identity (GDHub's game pad shows PlayStation buttons)

Status: **plan v1, approved by the owner 2026-12-07 19:06 ("OK, apprall"); reviewed by three independent reviewers (1 blocker, 42 should-fix and nits, all folded in; "Review answers" at the end).** The apprall covers PS1, PS2 and PS5 (after its mockup), stopping for the owner's hands, the mockup, PS-Q1 and before every install; never PS4 or PS6; PS3 only on the owner's word after PS2. **PS2 waits for the Omega** (the owner, 2026-12-08 11:31: "Focus only on Omega, this whole thing why I started"): the host check runs with the Omega once it drives GDHub's pad (Omega plan O3a), never with the Envision. PS1 installed 2026-12-07 20:32; see "PS1 results".

The owner, 2026-12-07 17:37, on the Omega plan's question 10 (Xbox buttons in games): "you should make to PS buttons, because this is certified PS controller"; 18:26: "Plan it now". Recorded in `docs/plans/omega-plan.md` ("Answers", 2026-12-07 17:37).

- **What it is:** today GDHub's one virtual game pad presents itself to games as an Xbox Wireless Controller (045E:02E0, a 16-byte report). This plan adds a **PlayStation identity**: the pad presents itself as a wired **DualSense** (054C:0CE6), so games and services can show ✕ ○ □ △, Create, Options and PS.
- **Driver:** PS1, PS2 and PS5 are **app-only** (driver build 25 stays; every install `--same-build`). PS3, PS4 and PS6 are driver steps or depend on one; each waits for the owner's word (the Omega plan's safety rule 2; receiver-takeover §7.1).
- **Beside the Omega plan:** see "Working beside the other plans". The Omega shows PlayStation buttons in games once its O3 and this plan's PS5 are done.
- **Facts** were researched read-only on 2026-12-07: SDL's sources (the versions inside Steam, GeForce NOW and Shadow), Apple's own DualSense support on this Mac (macOS 27), GDHub's code, and prior projects. Sources are cited inline.

## What you get (expected; PS2 checks each)

- **Expected:** the Mac's Game Controllers (and games that use it) and Steam show PlayStation buttons for GDHub's pad; **Shadow** shows PS4 buttons in Windows (its client knows only Xbox 360, Xbox One and DualShock 4 types); **GeForce NOW** only in games NVIDIA enables for a PlayStation pad on its servers (other games get a standard pad with Xbox buttons).
- **The PS button is expected to reach Game Controllers** (not seen yet; today's Xbox identity loses Guide there). A game that uses it gets it; otherwise macOS may act on it (Launchpad or the Games app). PS2 asks which.

**What it costs, said plainly:**
- **While the pad is a PlayStation pad, the Envision's Driver path stands down** to the App path (the engine posts), because the driver builds only Xbox reports today. Measured on 2026-11-10: controller → pad 0.13 ms on the driver against 0.41 ms on the App path (HANDOFF). On the App path an engine crash unplugs the pad until the engine is back; on the Driver path it keeps working. GDHub does the stand-down by itself (`TapSupervisor` stand-down, tested in PS1). Keeping a PlayStation pad on the Driver path is PS6, a driver step.
- **The Omega's own Driver path (Omega plan O9) also needs PS6** while its pad is a PlayStation pad; until both are built, the Omega's PlayStation pad runs on the App path.
- **If the two controllers show different identities, every change of driving controller unplugs and replugs the pad** in every game (about 0.3 s, up to about 2.3 s if the driver is still removing the old pad; a game may pause or give a new player slot). Under the Omega plan's "the controller last pressed drives" (V3-Q3, still open) that can happen mid-game, and the press that took over is lost. A churn guard (D4) limits it; only "both controllers PlayStation" avoids it.
- **The PS button** reaches macOS and the programs and may open their home screens or overlays.
- **While the pad is a PlayStation pad, the engine re-sends the pad's state** when nothing else was sent for 8 ms (a keep-alive the streaming services need, D3): a small constant cost, stopped while the Mac sleeps. PS1 measures it.
- Rumble, the light bar and motion are not part of this plan (the Omega has no rumble; its light is the vendor channel's, Omega plan O10).

## What we know (researched 2026-12-07)

| Topic | Finding | Source |
|---|---|---|
| The Mac's Game Controllers adopts it | `AppleGameControllerPersonality` has `GCIOMatchVirtual = true` for 054C:0CE6 (DualSense), 0DF2 (Edge), 09CC and 05C4 (DualShock 4): the same path GDHub's Xbox pad took at first light (M1, 2026-11-08) | `plutil` of `/System/Library/Extensions/AppleGameControllerPersonality.kext/Contents/Info.plist`; `docs/research/host-identity-matrix.md` |
| What Apple's DualSense support accepts | `DualSenseHIDServicePlugin` takes report 0x01 only at **exactly 64 bytes** when the Transport is not "Bluetooth" (10 bytes on Bluetooth), or 0x31. Transport is matched exactly: "USB", "Bluetooth", "BluetoothLowEnergy" (today's "Bluetooth Low Energy" matches none) | disassembly of `/System/Library/HIDPlugins/ServicePlugins/DualSenseHIDServicePlugin.plugin` and `GameControllerIO.framework` (`-[GCGamepadHIDServicePlugin initWithService:]`) |
| Virtual pads and Apple's support | If the pad is flagged `isVirtual`, Apple's Sony plugins read no feature report and send no output; input still works. Whether a DriverKit pad gets the flag is **not known** (PS2 records it) | same disassembly; Apple's forum answer, thread 812774 |
| SDL (Steam 3.4.0; GeForce NOW 2.32.10; Shadow 2.24.2) | 054C:0CE6 is a PS5 pad in all three. A feature-report failure never rejects the pad. **SDL 2 decides "USB" only if a 64-byte report arrives within 16 ms of opening**; otherwise it treats the pad as Bluetooth in a reduced mode, and 2.32 (GeForce NOW) disconnects it after 500 ms without a report. SDL 3 (Steam) takes USB from the Transport "USB" | SDL `src/joystick/hidapi/SDL_hidapi_ps5.c` at release-2.24.2 (575–600), release-2.32.10 (384–410, 778–800), release-3.4.0 (401–417, 880–893) |
| GDHub sends on change only | The engine posts only when something changed (capped at `vpadMaxRateHz`, 2000/s by default; 250 only in tests); an idle pad sends nothing | `VirtualPadSink.swift:138–147, 568, 654–660, 703`; `EngineService.swift:75` |
| Feature reports | GDHub's driver answers every feature request "unsupported" (`GDHubVirtualPad::getReport`, a D5 stub). SDL reads 0x09 (serial), 0x20 (firmware: decides the rumble format) and 0x05 (calibration, when motion is on); GeForce NOW reads 0x05; Apple's plugin, if not virtual, reads 0x20, 0x05, 0x09, 0x0B | the driver source; SDL; `libGeronimo.dylib` strings; the plugin |
| DualShock 4 in SDL 2 | SDL 2 decides "USB" for a DualShock 4 only if feature 0x12 is answered: without the driver step a DS4 runs reduced in Shadow and GeForce NOW | SDL `SDL_hidapi_ps4.c` release-2.24.2 497–539, release-2.32.10 `InitDevice` |
| DualSense Edge (0DF2) | Four extra bits (Fn left/right, back paddle left/right, byte 10 bits 4–7); SDL 2.24.2 (Shadow) does not know 0DF2 | SDL `controller_type.c` release-2.24.2 line 142; `SDL_hidapi_ps5.c` 3.4.0 1290–1299 |
| Shadow | Its client can plug only Xbox 360, Xbox One or DualShock 4 into Windows; a DualSense arrived there as a DualShock 4 (2021). Its compatibility mode (off here) would make every pad an Xbox One | `strings` of `ShadowPCDisplay`; `~/.shadow/config-prod`; reWASD forum, March 2021 |
| GeForce NOW | Synthesises DualShock 4 / DualSense on the server per game (`allowSynthesizedDS4/DS5`, cross-synth DS5→DS4); the logged session here: "DS4: yes, DS5: no", the game "standard gamepad" | `strings` of `libGeronimo.dylib`; `geronimo.log.bak` |
| Fits GDHub's pad pipe | Sony's wired DualSense descriptor is 273 bytes: one input (0x01, 64 bytes), output 0x02 (48), features ≤ 64 bytes, inside every `DeviceSpec` limit (descriptor ≤ 1024, input ≤ 64, ≤ 4 inputs). The Bluetooth form (0x31, 78 bytes with CRC) does not fit the 64-byte cap and is not needed | nondebug/dualsense `report-descriptor-usb.txt`; `DextProtocol.swift:107–112`; `GDHubProtocol.h:61–64` |
| App path takes any identity | `MapBlobEncoder` supports only `xbox-bt16*` layouts (`MapBlobEncoder.swift:118`), so for another identity the engine posts the identity's own Swift report (`VirtualPadSink.swift:617–641, 692–712`) and the Driver path stands down to INERT (`TapSupervisor.swift:473–480, 806–815, 918`; it arms SHADOW once first). No `Shared/` code runs | GDHub source |
| The driver's report builder | Builds from zeros with 16-bit axes, a 1-based hat and bits only; a DualSense report needs 8-bit axes, a 0-based hat with 8 = none and touch bytes 0x80. So the Driver path needs new `Shared/` encodings (a driver change) | `Shared/GDHubXlate.c:514–537`, `GDHubXlate.h:94–101` |
| The default must not change | `Shared/GDHubDefaults.h` is generated from `PadIdentity.default` and pins the 559-byte Xbox spec; the driver's self-test checks it | `Shared/GDHubDefaults.h:4–25, 61`; `GDHubXlateGlue.cpp:21–38` |
| Prior art | JoyCon2Mac publishes a DriverKit DualSense (054C:0CE6, Transport "USB", 64-byte 0x01, answers 0x09 and 0x20); OpenJoystickDriver (installed here, not running, "registered to launch at login") has DualSense and DS4 profiles | github.com/OZORDI/JoyCon2Mac; `strings` of OpenJoystickDriver |

## Design

### D1. The identity (data, app-only)

A new `PadIdentity` **`dualsense-usb`** in `PadIdentity.all`, **never the default** (the Xbox `xbox-bt16-02e0` stays the default and the fallback):
- VendorID 0x054C, ProductID 0x0CE6, VersionNumber 0x0100, **Transport "USB"**, Manufacturer "Sony Interactive Entertainment", Product "DualSense Wireless Controller", SerialNumber "GDHub-1" (the duplicate check knows GDHub's pad by it), report interval 4000 µs.
- **Descriptor:** Sony's wired DualSense report descriptor, its 273 bytes with a one-line source note (not the annotated dump text), so feature and output reports are declared as on the real pad. A test pins its size and that `HIDReportSizer` finds exactly one input report, 0x01 of 64 bytes.
- **Not** the Omega's own PlayStation descriptor: its layout differs after byte 10 (timestamp, battery and touch one byte earlier), and SDL would read its idle touch bytes as two fingers held.
- It is **left out of the in-app Driver menu's identity list** until PS5 (that menu saves what it publishes).

### D2. The report (a Swift builder, app-only)

`PadReportBuilders.dualSenseUSB` writes report 0x01, 64 bytes, from `PadState` (offsets include the ID byte):

| Bytes | From |
|---|---|
| 1, 2 / 3, 4 | left / right stick, u8, centre 0x80, right and down larger (`PadState` is up-positive: Y negated) |
| 5, 6 | L2, R2: `round(t × 255)` from `PadState`'s 0…1 (already deadbanded) |
| 8 low nibble | hat, 0 N … 7 NW, **8 = none** |
| 8 bits 4–7 | □ (X), ✕ (A), ○ (B), △ (Y) |
| 9 | L1, R1, L2 digital (exactly when byte 5 > 0), R2 digital (byte 6 > 0), Create (View), Options (Menu), L3, R3 |
| 10 | PS (Guide) bit 0; bits 1 (touchpad) and 2 (mute) stay 0 |
| 7, 12–15, 28–31 | 0 in the builder; stamped by the sink at post time (D3) |
| 33, 37 | **0x80** (no finger on the touchpad) |
| 53, 54 | 0x2A (battery full, on USB power), 0x08 (USB) |
| everything else | 0 (no motion) |

- The neutral report (sticks 0x80, hat 8, touch 0x80) is what the driver's watchdog and "neutral" send; a report built from zeros would read as D-pad up held and two fingers on the pad. Tests pin the neutral bytes, every button bit, the hat, stick ends and the trigger bits.
- **No change to `PadButtons`, `PadOutput` or the mapping model in this plan.** In the PC position (the Omega plan's choice) the Omega's touchpad click arrives as Back, so it reaches games as **Create**. A touchpad or mute output comes with the Omega's PlayStation-position reader (Omega plan O8), under the Omega plan's control id and rollback row.

### D3. A keep-alive while the pad is a PlayStation pad (app-only)

SDL 2 (Shadow, GeForce NOW) needs a report within 16 ms of opening the pad, and GeForce NOW drops a silent "Bluetooth" pad after 500 ms. A real DualSense sends every 4 ms. So:
- **A sink timer re-sends when nothing was posted for 8 ms** (play adds nothing). It runs only while a PlayStation identity is created, the driver does not drive the pad and the Mac is awake: started where the heartbeat starts; stopped in `resetDeliveryState`, after the `willSleep` neutral, on destroy, device lost and connection lost; restarted at `didWake`.
- It calls the transport's post directly with the last report 0x01 sent, or the identity's neutral when there is none. It bypasses `deliver`/`flush`, the rate cap and the equal-frame drop, which stay unchanged for both identities. If it fires more than 2 s late, it sends the neutral (like `heartbeatStalled`), never a stale held state over the driver watchdog's neutral.
- **The sink stamps** the sequence byte (7) and the timestamps (12–15, 28–31) on a copy of every DualSense report it posts, change or keep-alive, from one counter per created pad (reset at create; 0.33 µs units). The kept last report stays unstamped, so the byte comparison is unchanged.
- Tests: no last report; a late fire; a switch back to Xbox stops it; byte 7 rises by one per post and the timestamp only grows. **A no-hands check in PS1**, pad published and idle for 60 s, against the Xbox pad idle: engine CPU and idle wake-ups (`top -stats pid,cpu,idlew`), `HIDIdleTime` keeps growing (`ioreg -c IOHIDSystem`), the display sleeps on its timer, `pmset -g assertions` shows no new assertion.

### D4. Choosing the identity

- **For the trial (PS2, app-only), a Developer-only engine-link command `padTrial(identity, pattern: off | once | loop)`** (additive; an older engine answers "unsupported command"):
  - it publishes with **`persist: false`**: `vhid.pad.identity` and `vhid.pad.enabled` are never written, so an engine crash or restart publishes the stored identity again;
  - it notes what was published before (that identity, or no pad) and puts **that** back at the row's end, on Stop, on Back past the publish step (Back into it publishes again) and when the connection ends;
  - it starts or stops the pad's test pattern in the engine (today only the `--test-pattern` launch flag can); the pattern only after the pad is published;
  - the trial pattern leaves out Guide; one separate step presses PS once.
- **The app follows the engine, never the defaults key:** the command's answer and an engine event on every identity change carry the published identity, and `VirtualPadReader`, `DevRunCore` and `DevJudge` take the matching decoder. The DualSense decoder is Swift-only (its own offsets; no `GDX_ENC_*` or `GDX_ITEM_*` constants, nothing under `Shared/`, no new `PadItem`), converts the Sony hat (8 = none) to `PadDecodedState`'s numbering, ignores the stamped bytes, and the judge counts a report only when its decoded state changed.
- **Driver-path work keeps the Xbox pad:** a Developer run whose template lists a driver or shadow path, and the after-install "1. Full check" on Driver, publish the Xbox identity for their length and put the controller's identity back at the end; the run report records both changes in `pathEvents`.
- **If publishing the PlayStation pad is refused** (another 054C:0CE6 is present: a real DualSense, or OpenJoystickDriver's DualSense profile), **GDHub publishes the Xbox pad instead** and the status says why. After publishing, a match watch on 054C:0CE6 with another serial logs it and shows a warning (Developer); it never unpublishes by itself. The existing warning names the copy's identity rather than "Xbox 360".
- **For everyday use (PS5):** the identity is **a setting of the controller**, stored with its device files (like its profiles under the Omega plan's V3-Q2), not the global key; the mockup shows it on the controller's page; the Mapping menu names outputs as that controller's pad shows them (✕ for A, Create for View) while profiles keep identity-neutral output ids, so a controller's own profiles work under either identity.
- **Churn guard (PS5):** an identity change waits until the new controller has driven alone for 2 s with nothing held (the Omega plan's driver re-arm rule), never during a Developer run (the arbiter's pin covers the identity). Test: 50 quick switches give a bounded number of replugs.

### D5. What needs the driver (each on the owner's word, never in PS1, PS2 or PS5)

- **PS4, feature reports and a driver-side repeat:**
  - `DeviceSpec` version 2 **only for identities that carry a feature table**; the Xbox identities keep their version-1 spec byte for byte (`GDHubDefaults.h`, every GDHM blob's spec CRC, pinned-pad adoption unchanged); the driver accepts both versions; a hello capability bit, so the app never sends version 2 to an older driver.
  - `getReport` answers from the table with the report ID first and the length including it: 0x05 calibration (41 bytes), 0x09 pairing (20, an address unique to GDHub), 0x0B (42), 0x20 firmware (64, version ≥ 0x0224 so every SDL uses one rumble format); for a DualShock 4: 0x02, 0x12, 0xA3. It may also answer an input request with the last report (the Developer reader's seeding needs it today).
  - The repeat runs on the pad's queue and replays **the last bytes handed to `handleReport`, neutrals included** (watchdog, switch, stop, hold), only for identities that ask for it. A driver test: a held state posted, the watchdog's neutral, then every repeat is neutral.
- **PS6, a PlayStation pad on the Driver path:** new items in the GDHM format after remap-step2's GDHM v2 (8-bit axes, an 8-bit trigger, the Sony hat, a neutral template base, a trigger-derived bit, touchpad and mute), the parity record widened to 64 bytes. Needed for **any** controller on the Driver path while its pad is a PlayStation pad: the Envision if PS-Q1 says so, and the Omega as soon as O9 is wanted (O9 then includes PS6).

## Phases

| # | Id | Title | What it delivers (done when) | Owner's hands? | Status |
|---|---|---|---|---|---|
| 1 | PS0 | Plan, reviews, the owner's OK | This plan reviewed; the owner's OK quoted. The Omega plan's V3.0, V3-Q7 and "Not in this plan" point here (names follow the pad's identity); HANDOFF gets an in-flight entry | The OK | ✅ done 2026-12-07 19:06 ("OK, apprall") |
| 2 | PS1 | The DualSense identity on the App path (app-only) | D1–D4's trial parts: the identity, descriptor, builder, keep-alive with stamping, `padTrial` with the pattern, the engine event, the DualSense decoder, the refused-publish fallback and watch; tests (D1–D4 and a `TapSupervisor` test: publishing `dualsense-usb` with the Driver path ends INERT within one push, no fallback or limiter entry, publishing Xbox again re-arms SHADOW; an engine restart mid-trial publishes the pre-trial identity; `vhid.pad.identity` unchanged after a trial). The no-hands check of D3. Installed (asked first) | "1. Full check" on Driver with the Envision after the install (`scripts/receiver-check.sh`: LIVE on driver 25, no fallback, no `tapBreakerTrippedAt`) | ✅ installed 2026-12-07 20:32 (the Envision's check outstanding; finding PS1-F1 before PS5) |
| 3 | PS2 | The host check (owner's hands; "Every controller. PlayStation pad: what each program shows") | The row below. `docs/research/host-identity-matrix.md` gets a DualSense row | **Yes**, about 30–40 minutes (GeForce NOW's queue and Shadow's start-up included); it can share a sitting with the Omega plan's P4 (Omega 6), which also opens Steam, Shadow and GeForce NOW | planned (the row is installed; runs with the Omega after Omega plan O3a) |
| 4 | PS4 | Feature reports and the driver's repeat (**driver step, on the owner's word**) | D5's first item; its own reviewed sub-plan; PS2's row again | Yes | planned (conditional) |
| 5 | PS3 | DualShock 4 (needs PS4) | Only if PS2 shows Shadow or GeForce NOW giving Xbox buttons or a reduced pad with the DualSense: the DS4 identity (054C:09CC) with its feature answers (0x12, 0x02, 0xA3) and builder; PS2's row again | Yes, if run | planned (conditional) |
| 6 | PS5 | The everyday choice | After PS-Q1. A mockup first; the identity per controller (D4); the churn guard; the status and the Driver menu say which identity runs and why the Envision's Driver path stands down; a saved template for the switch between controllers. Starts after the Omega plan's O5 (per-device settings) and installs after its O3 (the arbiter); with "both controllers PlayStation" it needs neither and can follow PS2 | Look at the mockup; the OK; the switch row; "1. Full check" on Driver after the install | planned (blocked by PS1-F1 until solved) |
| 7 | PS6 | A PlayStation pad on the Driver path (**driver step, on the owner's word**) | D5's second item | Yes | planned (conditional) |

- **Progress:** while a PS phase is being worked, the bar counts this ledger; otherwise the Omega plan's. Counted rows: PS0, PS1, PS2, PS5 (N = 4; PS5 is phase 4/4). PS4, PS3 and PS6 join N when the owner says yes to them; otherwise they are marked skipped.
- **An "apprall" on this plan covers** PS1, PS2 and PS5 (after its mockup), stopping wherever the owner's hands are needed, at the mockup, at PS-Q1 and before every install (asked). Never PS4 or PS6; PS3 only on the owner's word after PS2.

### The PS2 row ("Every controller", numbered in that list as the picker shows it)

Recorded automatically (registry and log reads only; nothing is sent to any device):
- `scripts/vhid-check.sh` on the pad: VID:PID, Transport, MaxInputReportSize 64, the bound driver, `isVirtual` and `HIDVirtualDevice` on the pad and on its `AppleGCHIDUserEventDriver` child;
- the DualSense plugin's log during publish (`log stream`; "Unable to retrieve firmware info from DualSense" means the not-virtual path);
- what `gcprobe` reports (category, each pattern step);
- every device with 054C:0CE6 and its serial, and the synthetic-copy count;
- Shadow's log line "ask OCapture to plug gamepad … as …" and `gamepad.compatibility_mode`;
- GeForce NOW's log lines for DS4/DS5 synthesis and any "Unable to read DS_FEATURE_REPORT_CALIBRATION".
None of these log lines is committed with account, session or host data.

Steps (each question lists every answer, then "Something else" and "Not sure"; Back on any step; Back past the publish step puts the earlier pad back):
1. Consent: the row publishes a PlayStation pad for a while, presses its buttons in System Settings only, and puts the earlier pad back at the end; Stop ends it with nothing lost.
2. Publish the DualSense pad. If publishing is refused, the row says so and asks: "Another DualSense or OpenJoystickDriver is on" / "I don't know why" / …
3. System Settings ▸ Game Controllers, the pattern running once (no Guide): "Listed as a DualSense with PlayStation symbols" / "Listed with Xbox symbols" / "Not listed" / "Two controllers listed" / "It disconnects and reconnects".
4. One PS press: "Nothing happened" / "Launchpad or the Games app opened" / "Something on the screen changed".
5. Steam (the pattern is stopped; the owner presses buttons on Steam's controller test page): "PlayStation buttons" / "Xbox buttons" / "No controller" / "Two controllers" / "Steam opened Big Picture or its overlay" / "Steam not installed or not tried".
6. GeForce NOW, in a game whose log says DualShock 4 or DualSense synthesis is on (the row names one if the log shows it): "PlayStation buttons in the game" / "Xbox buttons in the game" / "No controller" / "The controller disconnects" / "GeForce NOW not tried".
7. Shadow (compatibility mode off): "Windows shows a DualShock 4" / "Windows shows an Xbox pad" / "No controller" / "Shadow took the receiver off the Mac and the controller stopped" / "Shadow not tried".
8. The earlier pad back: "Back as it was" / "Still the PlayStation pad" / "No pad at all".

## PS1 results (2026-12-07)

- **Built and installed 2026-12-07 20:32** (commit 5f62f5c and its review fix; app-only, driver build 25, `--same-build`; rollback copy `~/GDHub-rollback/pre-ps1-1207-2031/`). Engine steady for 30 s, the owner's files equal to their copies. Not yet done: "1. Full check" on Driver with the Envision (its receiver was not plugged in at the install).
- **The no-hands check of D3** (the engine run by hand with `--engine-foreground --publish-pad <identity>`, the pad idle 30 s, then the LaunchAgent restored):

| Pad published, idle | Engine CPU | Idle wake-ups a second (`top`) | Energy (`top`) |
|---|---|---|---|
| `dualsense-usb` (keep-alive on) | 2.9 % | about 41 | 3.0 |
| `xbox-bt16-02e0` | 0.1 % | about 2 | 0.2 |

- **Finding PS1-F1, it keeps the Mac awake:** while the PlayStation pad sat idle, `pmset -g assertions` showed a **UserIsActive** assertion named "com.apple.powermanagement.kernel.useractive GDHubVirtualPad:kIOHIDSystemActivityTickle": the keep-alive's reports count as user activity, so with the PlayStation pad published the display would not sleep on its timer. (`HIDIdleTime` could not be judged: the owner's mouse was in use.) Acceptable for a test row while the owner sits at the Mac (PS2); **not acceptable for everyday use: PS5 cannot start until it is solved.** To find out before PS5, in this order: whether identical reports (no stamped sequence and timestamps) still tickle; whether the keep-alive can stop once the pad has been idle a while without SDL 2.32 (GeForce NOW) disconnecting it (it drops a "Bluetooth" pad after 500 ms of silence, which only happens when its 16 ms probe at open missed); whether the driver can publish the pad so that its reports do not tickle user activity (a driver step, PS4). Each is tried as a no-hands check like this one.

## The owner, 2026-12-08 12:33 (after O3a)

"You are using an Xbox driver for a PlayStation-certified controller in PC mode. macOS know when is Playsation dirver or Xbox". **Answered PS-Q1: the Omega shows PlayStation buttons** (the Envision stays an Xbox pad and keeps its Driver path). Built now, as **PS5a** (before PS5's menu choice and its mockup):
- the identity is **a setting of the controller as data**: `omega-device.json` gains `padIdentity: "dualsense-usb"`; a controller without one uses the saved or default identity (the Envision: Xbox);
- when the driving controller changes (Omega plan's arbiter), the sink publishes the driver's identity, after the churn guard (the new controller has driven 2 s with nothing held), never while a Developer pad trial runs;
- **PS1-F1's mitigation:** the keep-alive runs only while the driving controller is active (its presence); when the Omega is off or asleep it stops and the Mac sleeps as usual. Re-measured after the install;
- the status and the Driver menu say which identity runs.
PS2 (the host check) then runs with the Omega as planned. PS5's menu choice (with its mockup) comes later.

## PS5a results (2026-12-08)

- **Installed 2026-12-08 12:58** (commit d9d5d51; app-only, driver build 25; rollback `~/GDHub-rollback/pre-ps5a-1208-1257/`). Engine steady for 30 s, the owner's files equal to their copies.
- **First light with the Omega (13:00:11):** the Omega woke, "pad driven by: omega", the engine published `dualsense-usb` at once (the Omega was the first controller on). Registry: VendorID 1356 (054C), ProductID 3302 (0CE6), Transport "USB", bound to `AppleGCHIDUserEventDriver` with `GameControllerSupport = Yes` and `GameControllerCategory = "ps5"`; no `isVirtual` property seen.
- **The owner's System Settings ▸ Game Controllers:** "DualSense Wireless Controller — Connected"; the controller's page shows the PlayStation logo, Cross / Circle / Square / Triangle, L1, R1, the light-bar colours and haptic feedback. The list's icon showed the Xbox logo at first (macOS keeps the icon it drew for the same device); the owner, 13:03: "it all good".

## Working beside the other plans

- **PS phases install only between Omega phases**, never with half-done Omega code on `main` (the Omega plan's install rules); Remap-step2's S5–S6 stay on their branch while any PS phase needs `--same-build`.
- **PS4 and PS6 are sequenced with remap-step2's S5–S7 and the Omega plan's O9**; when the first of them comes up, the owner is asked whether to fold them into one driver update (as the Omega plan's question 19).
- **PS5 depends on the Omega plan**: O5 for the per-controller setting, O3's arbiter for "last pressed".

## Safety

- **No driver change in PS1, PS2 and PS5:** nothing in `Dext/`, `Shared/` or project.yml's driver block; `PadIdentity.default` stays `xbox-bt16-02e0`. Every install `--same-build`, asked first, the owner's files copied before and compared after, the 30 s engine watch.
- **Never two pads with one identity** (D4's refused-publish fallback and watch).
- **Nothing is sent to any controller.** Output reports games send to the PlayStation pad (light bar, rumble) are accepted and dropped by the driver, as today; never forwarded to the Omega.
- **The earlier pad comes back** at the end of every trial row, on Stop, on Back past the publish step and when the connection ends; nothing of a trial is saved, so a restarted engine publishes the stored identity.
- Public repository: every commit runs `scripts/tools/commit-scan.py`; Sony's descriptor is committed as bytes with a one-line source note; the matrix quotes no log line with account, session or host data.

## Back to Xbox, undo, macOS updates

- **In PS5**, the controller's choice is one click away (its page) and takes effect at once.
- **A terminal fallback** (goes into HANDOFF with PS1): `defaults write com.interlinked.gdhub vhid.pad.identity -string xbox-bt16-02e0`, then `scripts/engine-agent.sh` restart.
- **Rolling back past PS1:** an older build does not know `dualsense-usb` and publishes the Xbox default; nothing to copy. Past PS5: an older build ignores the per-controller setting and publishes Xbox; the settings file is on the copy-before / compare-after list.
- **After every macOS update**, PS1's no-hands first light (registry, `gcprobe`, the plugin log) is re-run before the owner plays; on a failure every controller goes back to Xbox and the owner is told. (Apple's own answer: faking a natively supported controller may break with any update.)

## Question for the owner

**PS-Q1. Which controllers show PlayStation buttons?** Asked before PS5 (after PS2 and the Omega plan's V3-Q3), not with the OK on this plan.
- The Omega only (the Envision stays an Xbox pad and keeps its Driver path; switching controllers replugs the pad)
- Both controllers (no replug on a switch; the Envision runs on the App path, 0.41 ms against 0.13 ms, until PS6)
- A choice per controller in GDHub (each switch between different identities replugs the pad)
- Something else / Not sure (then: the Omega only)

**PS-Q2** (only if PS2 shows Shadow or GeForce NOW giving Xbox buttons or a reduced pad with the DualSense; asked after PS4): DualSense everywhere / DualShock 4 everywhere / Let GDHub pick per service (later) / Something else / Not sure (then: DualSense).

## Not in this plan

- Rumble and the light bar (the driver does not deliver output yet; the Omega has no rumble; its light is the vendor channel's, Omega plan O10).
- Motion and touch (the Omega has neither in the PC position); touchpad and mute outputs (with the Omega's PlayStation-position reader, Omega plan O8).
- The DualSense Edge's paddles and Fn buttons (later, for the Omega's PC position; SDL 2.24.2 inside Shadow does not know the Edge).
- Two pads at once (two players): a driver change.

## Review answers (draft → v1)

Three independent read-only reviews (code truth; the owner's rules and safety; design gaps), 2026-12-07: 1 blocker, 42 should-fix and nits, overlapping; each checked against the code before it was folded in.

| Finding | Severity | Where it went |
|---|---|---|
| The engine cannot run the test pattern on the owner's set-up (only a launch flag starts it) | blocker | D4 `padTrial(… pattern:)`; PS1 |
| The trial identity would be saved and come back after an engine restart; "put back" assumed Xbox | should-fix (three reviewers) | D4 (`persist: false`, the earlier pad put back); Safety; PS1 test |
| The repost could not work through the sink as written (dedupe, emptied last report, a pure builder, timer lifecycle, stale bytes after a stall) | should-fix (two reviewers) | D3 rewritten |
| A constant repost: CPU, wake-ups, sleep | should-fix (two reviewers) | D3 keep-alive only on silence, stopped in sleep; the no-hands check |
| Sequence and timestamps cannot come from a pure builder | should-fix | D2, D3 stamping |
| The Developer reader and judge take the identity from saved settings; a decoder "the same way" would touch `Shared/` | should-fix (two reviewers) | D4 (the app follows the engine; a Swift-only decoder) |
| `PadButtons` widening and `PadOutput.touchpad` have no source in the PC position, collide with a control id, are a visible mapping change | should-fix (three reviewers) | D2: no mapping-model change in this plan |
| A stray press replugs the pad mid-game under "last pressed" | should-fix (two reviewers) | What it costs; D4 churn guard; PS-Q1 asked after V3-Q3 |
| The PS button and the pattern's Guide in programs | should-fix (two reviewers) | What you get; D4 (no Guide in the pattern); PS2 step 4 |
| Driver-path costs understated (Developer driver passes, after-install checks, engine crash, the Omega's O9) | should-fix (two reviewers) | What it costs; D4 driver-path work keeps Xbox; D5 PS6 |
| PS1 lists no hardware check of the Envision | should-fix | PS1 owner's hands |
| PS2's steps, title and outcomes not written; recorded items | should-fix (two reviewers) | "The PS2 row" |
| PS3 before PS4 cannot serve the hosts it is for | should-fix | Ledger order; PS3 needs PS4; PS-Q2 |
| PS5 needs O3 and O5; the setting's storage | should-fix (two reviewers) | PS5 row; D4 everyday |
| The refused-publish case leaves no pad; later duplicates | should-fix (two reviewers) | D4 fallback and watch |
| No "working beside the other plans" | should-fix | Its section |
| "What you get" stated as fact | should-fix | Marked expected |
| No undo or macOS-update rule | should-fix | Its section |
| Spec v2 would change every Xbox blob; the driver repeat could defeat the watchdog | should-fix (one reviewer each) | D5 PS4 |
| The rate cap, trigger scale, battery byte, switch time, in-app menu listing, stand-down test, ledger conventions, commit scan, other documents to amend | nit | Facts table; D1; D2; What it costs; PS1; ledger notes; Safety; PS0 |
