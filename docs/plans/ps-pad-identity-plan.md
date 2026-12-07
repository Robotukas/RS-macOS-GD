# PlayStation pad identity (GDHub's game pad shows PlayStation buttons)

Status: **plan v1 (draft, 2026-12-07), for review and then the owner's OK.** Nothing is built.

The owner, 2026-12-07 17:37, on the Omega plan's question 10 (Xbox buttons in games): "you should make to PS buttons, because this is certified PS controller"; 18:26: "Plan it now". Recorded in `docs/plans/omega-plan.md` ("Answers", 2026-12-07 17:37).

- **What it is:** today GDHub's one virtual game pad presents itself to games as an Xbox Wireless Controller (045E:02E0, a 16-byte report). This plan adds a **PlayStation identity**: the pad presents itself as a wired **DualSense** (054C:0CE6), so games and services show ✕ ○ □ △, Create, Options and PS.
- **Driver:** the first steps are **app-only** (driver build 25 stays; `--same-build`). Every driver step is named as one and waits for the owner's word (the Omega plan's safety rule 2; receiver-takeover §7.1).
- **Beside the Omega plan:** independent of its O3 (the trial uses GDHub's test pattern and the Envision); the Omega shows PS buttons in games once both are done.
- **Facts** below were researched read-only on 2026-12-07: SDL's sources (the versions inside Steam, GeForce NOW and Shadow), Apple's own DualSense support on this Mac (macOS 27), GDHub's code, and prior projects. Sources are cited inline.

## What you get

- Games and services that read pads the usual ways show PlayStation buttons for GDHub's pad: the Mac's Game Controllers (and games that use it), Steam, GeForce NOW and Shadow.
- **The PS button works** in Game Controllers games (Apple's DualSense support delivers it; today's Xbox identity loses Guide there).
- **What it costs, said plainly:**
  - **While the pad is a PlayStation pad, the Envision's Driver path stands down** to the App path (the engine posts), because the driver builds only Xbox reports today. GDHub does this by itself, safely (`TapSupervisor` stand-down). Keeping the Envision on the Driver path with PlayStation buttons is a later driver step (PS6).
  - Changing between the Xbox and the PlayStation identity is a replug for every game and service (the pad goes away and a new one comes, about 0.3 s). So it changes only when you change it, or when the driving controller changes (question PS-Q1), never in the middle of play.
  - **Shadow** shows a PlayStation pad to Windows as a **DualShock 4** (Shadow's client knows only Xbox 360, Xbox One and DualShock 4 types). Games there show PS4 buttons.
  - **GeForce NOW** decides per game on its servers whether a game gets a PlayStation pad (it makes a DualShock 4 for games NVIDIA enabled); other games get a standard pad with Xbox buttons.
  - Rumble, the light bar and motion are not part of this plan (the Omega has no rumble; motion and the light are later work).

## What we know (researched 2026-12-07)

| Topic | Finding | Source |
|---|---|---|
| The Mac's Game Controllers adopts it | `AppleGameControllerPersonality` has `GCIOMatchVirtual = true` for 054C:0CE6 (DualSense), 0DF2 (Edge), 09CC and 05C4 (DualShock 4), the same path GDHub's Xbox pad took at first light (M1, 2026-11-08) | `plutil` of `/System/Library/Extensions/AppleGameControllerPersonality.kext/Contents/Info.plist`; `docs/research/host-identity-matrix.md` |
| What Apple's DualSense support accepts | `DualSenseHIDServicePlugin` takes report 0x01 only at **exactly 64 bytes** when the Transport is not "Bluetooth" (or 10 bytes on Bluetooth), or 0x31. Transport is matched exactly: "USB", "Bluetooth", "BluetoothLowEnergy" (today's "Bluetooth Low Energy" matches none) | disassembly of `/System/Library/HIDPlugins/ServicePlugins/DualSenseHIDServicePlugin.plugin` and `GameControllerIO.framework` (`-[GCGamepadHIDServicePlugin initWithService:]`) |
| Virtual pads and Apple's support | If the pad is flagged `isVirtual`, Apple's Sony plugins read no feature report and send no output (no rumble, no light bar); input still works. Whether a DriverKit pad gets the flag is **not known**: checked at first light | same disassembly; Apple's forum answer (thread 812774) |
| SDL (Steam 3.4.0; GeForce NOW 2.32.10; Shadow 2.24.2) | 054C:0CE6 is a PS5 pad in all three. A feature-report failure never rejects the pad. **SDL 2 decides "USB" only if a 64-byte report arrives within 16 ms of opening**; otherwise it treats the pad as Bluetooth in a reduced mode, and 2.32 (GeForce NOW) disconnects it after 500 ms without a report. SDL 3 (Steam) takes USB from the Transport "USB" | SDL `src/joystick/hidapi/SDL_hidapi_ps5.c` at release-2.24.2 (575–600), release-2.32.10 (384–410, 778–800), release-3.4.0 (401–417, 880–893) |
| GDHub sends on change only | The engine posts a report only when something changed (capped at 250/s); an idle pad sends nothing | `VirtualPadSink.swift:568`; `docs/plans/driverkit-dext-design.md:592` |
| Feature reports | GDHub's driver answers every feature request "unsupported" (`GDHubVirtualPad::getReport`, a D5 stub). SDL reads 0x09 (serial), 0x20 (firmware: decides the rumble format) and 0x05 (calibration, when motion is on); GeForce NOW reads 0x05; Apple's plugin, if not virtual, reads 0x20, 0x05, 0x09, 0x0B | the driver source; SDL; `libGeronimo.dylib` strings; the plugin |
| DualShock 4 in SDL 2 | SDL 2 decides "USB" for a DualShock 4 only if feature 0x12 is answered, so a DS4 identity needs the driver step first | SDL `SDL_hidapi_ps4.c` release-2.24.2 497–539, release-2.32.10 `InitDevice` |
| DualSense Edge (0DF2) | Four extra bits (left/right Fn, left/right back paddle, report byte 10 bits 4–7); SDL 2.24.2 (Shadow) does not know 0DF2 | SDL `controller_type.c` release-2.24.2 line 142; `SDL_hidapi_ps5.c` 3.4.0 1290–1299 |
| Shadow | Its client can plug only Xbox 360, Xbox One or DualShock 4 into Windows; a DualSense arrived there as a DualShock 4 in 2021 | `strings` of `ShadowPCDisplay`; reWASD forum, March 2021 |
| GeForce NOW | Synthesises DualShock 4 / DualSense on the server per game (`allowSynthesizedDS4/DS5`, cross-synth DS5→DS4); in the session logged here the server said "DS4: yes, DS5: no" | `strings` of `libGeronimo.dylib`; `geronimo.log.bak` |
| Fits GDHub's pad pipe | Sony's wired DualSense descriptor is 273 bytes, one input (0x01, 64 bytes), output 0x02 (48), features ≤ 64 bytes: inside every `DeviceSpec` limit (descriptor ≤ 1024, input ≤ 64, ≤ 4 inputs). The Bluetooth form (0x31, 78 bytes with CRC) does not fit (64-byte cap) and is not needed | nondebug/dualsense `report-descriptor-usb.txt`; `DextProtocol.swift:107–112`; `GDHubProtocol.h:61–64` |
| App path takes any identity | `MapBlobEncoder` supports only `xbox-bt16*` layouts, so for another identity the engine posts the identity's own Swift report (`VirtualPadSink.swift:617–641`), and the Driver path stands down to INERT (`TapSupervisor.swift:473–480, 806–815`). No `Shared/` code runs | GDHub source |
| The driver's report builder | builds from zeros with 16-bit axes, a 1-based hat and bits only; a DualSense report needs 8-bit axes, a 0-based hat with 8 = none, touch bytes 0x80. So the Driver path needs new encodings in `Shared/` (a driver change) | `Shared/GDHubXlate.c:514–537`, `GDHubXlate.h:94–101` |
| The default must not change | `Shared/GDHubDefaults.h` is generated from `PadIdentity.default`; changing the default is a driver change | `Shared/GDHubDefaults.h:4–25` |
| Prior art | JoyCon2Mac publishes a DriverKit DualSense (054C:0CE6, Transport "USB", 64-byte 0x01, answers 0x09 and 0x20); OpenJoystickDriver (installed here) has DualSense and DS4 profiles that bind in Game Controllers and SDL | github.com/OZORDI/JoyCon2Mac; `strings` of OpenJoystickDriver |

## Design

### D1. The identity (data, app-only)

A new `PadIdentity` **`dualsense-usb`**, selectable, **never the default** (the Xbox `xbox-bt16-02e0` stays the default and the fallback):
- VendorID 0x054C, ProductID 0x0CE6, VersionNumber 0x0100, **Transport "USB"**, Manufacturer "Sony Interactive Entertainment", Product "DualSense Wireless Controller", SerialNumber "GDHub-1" (the duplicate check knows GDHub's pad by it), report interval 4000 µs.
- **Descriptor:** Sony's wired DualSense report descriptor byte for byte (273 bytes, from the public `nondebug/dualsense` dump), so feature and output reports are declared as on the real pad. A test pins its size and that `HIDReportSizer` finds exactly one input report, 0x01 of 64 bytes.
- **Not** the Omega's own PlayStation descriptor: its layout differs after byte 10 (timestamp, battery and touch one byte earlier) and SDL would read its idle touch bytes as two fingers held.

### D2. The report (a Swift builder, app-only)

`PadReportBuilders.dualSenseUSB` writes report 0x01, 64 bytes, from the pad state (offsets include the ID byte):

| Bytes | From |
|---|---|
| 1, 2 / 3, 4 | left / right stick, u8, centre 0x80, right and down larger |
| 5, 6 | L2, R2 analogue, u8 (canonical 0…1023 → 0…255) |
| 8 low nibble | hat, 0 N … 7 NW, **8 = none** |
| 8 bits 4–7 | □ (west), ✕ (south), ○ (east), △ (north) |
| 9 | L1, R1, L2 digital (set exactly when byte 5 > 0), R2 digital (byte 6 > 0), Create (view), Options (menu), L3, R3 |
| 10 | PS (home) bit 0, touchpad click bit 1, mute bit 2 |
| 7, 12–15, 28–31 | sequence and timestamps, advanced by the repost (D3) |
| 33, 37 | **0x80** (no finger on the touchpad) |
| 53, 54 | 0x0A (battery full, not charging), 0x08 (USB) |
| everything else | 0 (no motion) |

- The neutral report (sticks 0x80, hat 8, touch 0x80) is what the driver's watchdog and "neutral" send; a report built from zeros would read as D-pad up held and two fingers on the pad.
- `PadButtons` (all 16 bits used) widens to 32 bits with `touchpad` and `mute`; `PadOutput` gains `touchpad` so canonical button 18 (the Omega's touchpad) can reach it. The Xbox builders ignore the new bits; the GDHM blob and its pinned tests stay as they are (no `Shared/` change).

### D3. Reports keep flowing (app-only first)

SDL 2 (Shadow, GeForce NOW) needs a report within 16 ms of opening the pad, and GeForce NOW drops a silent "Bluetooth" pad after 500 ms. A real DualSense sends every 4 ms. So **while a PlayStation identity is published, the engine re-sends the last report every 8 ms** whether or not anything changed (a timer on the sink's queue, at most 125 reports a second on top of the changes), with the sequence byte and timestamps advancing. The equal-frame drop stays for the Xbox identity. A driver-side repeat (the driver re-sending on its own timer, saving the app's work) is part of PS4.

### D4. Choosing the identity (app-only)

- **For the trial (PS2):** the engine takes the identity from a new engine-link command (Developer only; today the Driver menu cannot switch the identity in engine mode, `DriverManager.publishPad` returns early unless in-app), so a Developer row can publish the PlayStation pad and put the Xbox pad back at its end, on Stop and when the app's connection goes.
- **For everyday use (PS5):** a choice per controller, as PS-Q1 answers, with a mockup first. The identity changes only when the driving controller changes (the Omega plan's arbiter), never mid-press: the arbiter's "neutral first" runs before the switch.
- The Developer read-back and judge (`VirtualPadReader`, `DevJudge`, `DevRunCore` use the Xbox decoder today) get a DualSense decoder chosen by the active identity, so a row can check what the pad sends.

### D5. What needs the driver (each on the owner's word, never in PS1–PS3)

- **PS4, feature reports and a driver-side repeat:** `DeviceSpec` version 2 carries a feature-report table (and a hello capability bit, so the app never sends it to an older driver); `getReport` answers from it with the report ID first: 0x05 calibration (41 bytes), 0x09 pairing (20, a fake address unique to GDHub), 0x0B (42), 0x20 firmware (64, version ≥ 0x0224 so every SDL uses one rumble format). For a DualShock 4: 0x02, 0x12, 0xA3. Optionally the driver re-sends the last input report itself every 4 ms.
- **PS6, the Driver path with PlayStation buttons** (only if the owner wants the Envision on the Driver path as a PlayStation pad): GDHM version 2 encodings in `Shared/` (8-bit axes, an 8-bit trigger, the Sony hat, a neutral template base, a trigger-derived bit, touchpad and mute items), the parity record widened to 64 bytes.

## Phases

| # | Id | Title | What it delivers (done when) | Owner's hands? | Status |
|---|---|---|---|---|---|
| 1 | PS0 | Plan, reviews, the owner's OK | This plan reviewed; the owner's OK quoted | The OK; PS-Q1 | ▶ current |
| 2 | PS1 | The DualSense identity on the App path (app-only) | D1–D4's trial parts: identity, descriptor, builder, the 8 ms repost, the engine-link command, the DualSense decoder; tests (descriptor size and sizer, neutral bytes, every button bit, hat, stick ends, trigger bits, repost timing, the Xbox default and GDHM unchanged). Installed (asked first) | None | planned |
| 3 | PS2 | The host check (owner's hands) | A Developer row in "Every controller": publishes the DualSense pad with the test pattern, records the pad's registry properties (`isVirtual`, the bound driver), then asks what System Settings ▸ Game Controllers, Steam, GeForce NOW and Shadow show (with every outcome, Back, "Something else", "Not sure"), puts the Xbox pad back at the end. `docs/research/host-identity-matrix.md` gets a row | **Yes**, about 15 minutes | planned |
| 4 | PS3 | DualShock 4 if needed | Only if PS2 shows a host that needs it: the DS4 identity (054C:09CC) and its builder; PS2's row again | Yes, if run | planned (conditional) |
| 5 | PS4 | Feature reports and the driver's repeat (**driver step, on the owner's word**) | D5's first item; its own reviewed sub-plan; PS2's row again | Yes | planned (conditional) |
| 6 | PS5 | The everyday choice (app-only) | A mockup first; the choice per controller (PS-Q1); the switch on a change of driving controller; the Driver menu and status say which identity runs and why the Envision's Driver path stands down | Look at the mockup; the OK | planned |
| 7 | PS6 | PlayStation buttons on the Driver path (**driver step, on the owner's word**) | D5's second item, only if the owner wants it | Yes | planned (conditional) |

Progress counts PS0–PS2 and PS5 (N = 4); PS3, PS4 and PS6 join N only when they are started.

## Safety

- **No driver change in PS1–PS3 and PS5:** nothing in `Dext/`, `Shared/` or project.yml's driver block; `PadIdentity.default` stays `xbox-bt16-02e0` (the generated `Shared/GDHubDefaults.h` and the driver's self-test depend on it). Every install `--same-build`, asked first, files copied before and compared after, the 30 s engine watch.
- **Never two pads with one identity:** the existing duplicate check refuses to publish while another device with 054C:0CE6 is present that is not GDHub's (a real DualSense, or OpenJoystickDriver's DualSense profile, which uses the same id).
- **Nothing is sent to any controller.** Output reports games send to the PlayStation pad (light bar, rumble) are accepted and dropped by the driver, as today; never forwarded to the Omega.
- **The Xbox pad comes back** at the end of every trial row, on Stop, and when the app's connection goes.
- Public repository: Sony's descriptor is published technical data; no serial, address or identifier of the owner's devices is committed.

## Questions for the owner

- **PS-Q1. Which controllers show PlayStation buttons?**
  - The Omega only (the Envision stays an Xbox pad and keeps its Driver path)
  - Both controllers (the Envision then runs on the App path until PS6)
  - A choice per controller in GDHub
  - Something else / Not sure (then: the Omega only)
- **PS-Q2** (only if PS2 shows Shadow or GeForce NOW does better with a DualShock 4): **DualSense everywhere, or DualShock 4 where it helps?** DualSense / DualShock 4 / Let GDHub pick per service (later) / Something else / Not sure (then: DualSense).

## Not in this plan

- Rumble and the light bar (GDHub's driver does not deliver output yet, D5; the Omega has no rumble; its light is the vendor channel's, Omega plan O10).
- Motion and touch (the Omega has neither in the PC position).
- The DualSense Edge's paddles and Fn buttons (later, for the Omega's PC position; SDL 2.24.2 inside Shadow does not know the Edge).
- Two pads at once (two players): a driver change.
