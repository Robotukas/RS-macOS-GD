# D8: GDHub's own keyboard and mouse, one path for every app

Status: **plan v2, approved by the owner 2026-12-01 18:34 ("Approve")** (v1 written the same evening; v2 takes in an independent review against
the code: 1 blocker, 13 should-fix, 7 nits, all answered below). Nothing in `Dext/`, `Shared/` or project.yml's driver block
changes before the owner says so (safety rule 5 of docs/plans/app-profiles-plan.md).

## Why

- The owner, 2026-12-01 18:12, with the Dune Awakening profile (SAX left and SAX right send 1): "Why does it work on Notes but
  not on GeForce Now? I mean keybinding keyboard 1", and then "it does read if I press from my keyboard".
- Cause, from GeForce NOW's own log (`geronimo.log`): each time a game stream takes focus it logs "Enabling HIDKeyboardManager"
  and "Enabling HIDRawMouseManager". In a stream it reads keyboards and mice from the HID devices themselves. GDHub posts its keys
  as macOS events (`CGEventSink`), which a stream never sees; the owner's real keyboard is a device, so it works.
- The owner, 18:15: **"we don want to have driver for each app, we want to have driver works with all apps rather specific"**;
  18:16, asked whether to plan D8 as the one way GDHub sends keys and the mouse to every app: **"Yes, plan it"**.

## What changes for the owner

- GDHub's driver gets a **keyboard** and a **mouse** next to its game controller. Every key, media key, mouse button, wheel step
  and pointer move that a control sends goes out through them, the same way for every app: an app that reads macOS events gets
  them as events (macOS makes events from any keyboard), and an app that reads devices (a GeForce NOW stream, maybe Shadow, games)
  reads them as a device. Nothing is per app.
- **The Device Control and Data Access switch is no longer needed** for keys and the mouse: a device needs no such permission.
  The old way (posted events, which needs the switch) stays only as the fallback while the driver has no keyboard and mouse
  (an older driver).
- **It behaves like a real keyboard and mouse**, which is new in three ways:
  - **A held key repeats** in a text field (SAX left held in Notes types 1111…), as a real key does; in a game a held key is
    simply held. A held media key keeps stepping the volume, as a real volume key does. (Today's posted key does not repeat.)
  - **The pointer**: macOS's acceleration applies, as to a real mouse (today the engine moves it to exact places). The speeds
    (slow, medium, fast) are tuned again after the install. Games read the raw movement.
  - **The wheel** goes through the Mac's scrolling settings (natural scrolling, acceleration) like a real wheel; its direction
    is checked after the install.
- macOS lists "GDHub Virtual Keyboard" and "GDHub Virtual Mouse" (System Settings → Keyboard, Mouse). It may show the **Keyboard
  Setup Assistant** once: a virtual keyboard cannot press the keys it asks for, so the answer is **Skip**, then the keyboard type
  measured in D8c (ISO or ANSI, see "Keys by position").
- With a mouse connected, macOS keeps scroll bars visible when "Show scroll bars" is set to "Automatically", and the setting
  "Ignore built-in trackpad when mouse is present" (off on this Mac) would switch the trackpad off: both are checked in D8c.

## Design

### Driver (dext, build 25)

- **Two devices at the root, beside the pad** (slots 1 and 2, reserved since the driver was designed: `GDHUB_SLOT_KEYBOARD`,
  `GDHUB_SLOT_POINTER`, `GDHUB_CAP_KEYBOARD`, `GDHUB_CAP_POINTER` in `GDHubProtocol.h`; spec validation already accepts them).
  Descriptors as driverkit-dext-design §4.7 (checked byte by byte in the review):
  - **Keyboard** 1209:4744 "GDHub Virtual Keyboard", serial GDHub-K1, `HIDDefaultBehavior`. Input 0x01, 31 bytes: ID, the
    modifier byte (E0…E7), a reserved byte, a 28-byte bitmap of usages 0x00–0xDF (every key the app can hold; the highest is F19,
    0x6E). Input 0x02, 3 bytes: one consumer usage (0…0x3FF; 0 = none). Output 0x01 (LEDs): accepted and ignored.
  - **Mouse** 1209:4745 "GDHub Virtual Mouse" (§4.7 said "Pointer"; this name is what the owner sees), serial GDHub-P1: input 0x01,
    8 bytes: 8 buttons, X and Y relative (±32767), wheel and horizontal wheel (±127).
  - The country code, names and descriptors travel in the engine's spec (`GDHubSpec.cpp`), so changing them needs **no** new
    driver build.
- **One small class for both** (`GDHubVirtualInput`, not two copies of the pad class): no tap, no hold, no source arbitration,
  which only the pad has. Its `setReport` completes at once (the keyboard's LED report). When it powers off or stops it sends its
  all-up report first. It gets its own queue rank (`DextSourceRulesTests` enforces the ranks).
- **project.yml**: two property tables at the root of `GDHubVirtualHID`: `GDHubKeyboardProperties` and `GDHubPointerProperties`
  (`IOClass AppleUserHIDDevice`, `IOUserClass GDHubVirtualInput`). No new personality. `scripts/build-xcode.sh` checks both keys
  are in the built Info.plist.
- **Root and registry**: per-slot create and destroy calls on the root (`GDHubVirtualHID.iig`), and two more slots in the registry
  core (stage, started, stopped, take, copy), never pinned: when the owner's client goes they are let go (all-up) and destroyed,
  also in the root's `Stop` and in `devTerminate`.
- **User client**: create, post, neutral and destroy per slot, with per-slot input buffers, "created" and "neutralised" flags. A
  slot-1 or slot-2 create is handled **before** the old orphan path (`GDHubOrphanForceDestroy`), which must never run for them (it
  would take down a pad the receiver tap drives). Hello advertises `CAP_KEYBOARD | CAP_POINTER` (also the decline build's hello);
  the status and status2 say which slots are live.
- **Nothing stays held**: the watchdog becomes per slot. When the client has been silent for 2 s, each live keyboard and mouse
  slot gets its all-up report (worst case about 2.25 s), **whatever drives the pad** (today the watchdog is gated on the pad and
  skips while the tap drives it LIVE).
- **No new entitlement**: `driverkit.family.hid.device` with `AppleUserHIDDevice` is what the pad already uses; the dext's
  provisioning profile (development, to 2027-11-08) already grants the HID set (survey 2026-12-01; Apple DTS: no other HID
  entitlement is needed).
- A crash in the new class takes the pad and the tap with it (one driver process, design §6.5.5): the class is kept as small as
  the pad's stub path, and its tests run in the core tests.

### Engine

- **`DriverHIDSink`**, a second `OutputEventSink` beside `CGEventSink` (`Engine/Keys/`). It keeps what is down and writes one whole
  report per change, built by pure, tested functions:
  - keys: the app's modifiers (shift, control, option, command) map to the HID bits (E1, E0, E2, E3); a modifier-only chord sets
    no bitmap bit; **two reports per chord edge**, as a real keyboard does it: modifiers first, then the key, on the way down; the
    key first, then the modifiers, on the way up;
  - media: one usage at a time; the last pressed wins, and letting go of another does not clear it;
  - mouse: buttons 0–4 (left, right, middle, back, forward) are HID buttons 1–5; a move is sent as dx, dy, split into ±32767
    steps; the wheel ±127 per report; positions are not used (the mouse is relative).
- **Queues (the review's blocker)**: every `DextClient` call must be on `vhidQueue`, and the sink is called on the poster's queue.
  The sink hands each report to `vhidQueue` with **`async` only, never `sync`** (one serial queue into another keeps the order).
  A `sync` would deadlock on sleep: `willSleep` runs on `vhidQueue` and waits on the poster (`releaseAll(.sleep, wait: true)`). A
  test runs the sleep release through the driver sink.
- **Which path**, the engine status's new `keysPath`:
  - `driver`: the driver's hello has both capability bits and both devices are up;
  - `waitingForDriver`: the driver has the bits but the devices are not up yet (start, reconnect);
  - `events`: the driver has no keyboard and mouse (an older driver): today's `CGEventSink` with its permission gate;
  - `none`: no driver connection and no permission.
- **The poster's gate** becomes "the driver path, or the macOS permission", everywhere the permission is read today: sending at
  all (`canPost`), key-ups, letting go of everything, the journal replay and `runTestInput`. On the driver path, losing (or never
  having) the permission changes nothing.
- **A path change never leaves a key down**: each held output records the path it went down on, and its release goes to that path.
  When the path changes, everything held on the old path is let go there first. The held journal becomes `{path, held}`: at start
  only `events` entries are replayed as posted key-ups; `driver` entries are cleared (the driver let go when the client went).
- **The devices are made when the driver connects** (at engine start, and again after every reconnect, as the pad is), and taken
  down when the engine stops; never by a game.
- **One heartbeat** on `vhidQueue`, owned by the engine core, runs while any slot exists (today it lives in `VirtualPadSink` and
  runs only while a pad is published, so a held key with no pad would be let go by the watchdog). A stall it detects is told to
  both sinks: the pad re-sends its state, the key sink re-sends what is down.
- **Sleep**: the engine's sleep release goes through the driver sink (queued); the device's own all-up at power-off is the
  backstop.
- Everything else stays: nothing is sent while GDHub is in front or while it edits, letting go of everything on stop,
  `postTestInput`. `ConsumerKeyMute` is unaffected (it acts only on the receiver's own volume keys).
- `DriverHIDSink.swift` and any new identity file the engine uses go into `EngineIsolationTests`' lists.

### Keys by position (ISO or ANSI)

- GDHub's key table places HID 0x35 and 0x64 the ISO way (`KeyCodes.swift`: § and `). macOS reads those two keys of a keyboard
  device according to its keyboard type, so the wrong type would swap § and ` against today's path. The owner's other keyboards
  are recorded as type 40 (`com.apple.keyboardtype.plist`) and the layout is British.
- **Measured in D8c**: the engine types usages 0x1E (1), 0x2D, 0x35 and 0x64 into TextEdit through the device, with each country
  code in turn (no driver build needed), and compares with today's path; the code that matches is kept, and is the answer for the
  Keyboard Setup Assistant.

### App

- The strip's "Keys and mouse need your OK…" line shows only on `events` (an older driver) when not allowed. On `driver` and
  `waitingForDriver` nothing asks for the permission, and picking a key output does not call `PostEventPermission.request()`.
- Developer only: the Driver menu shows the keyboard and the mouse with their state, read from the engine's status file
  (`state/engine-controller-status.json`; in engine mode the app holds no driver connection of its own).
- No other screen changes (so no mockup).

## Install and undo

- **D8a and D8b are built on a branch** (`d8-keyboard-mouse`) and merged at the install: once driver code changes, the build
  script refuses `--same-build` and a normal build is refused while the engine agent is installed, so main stays installable for
  any other fix in the meantime.
- **Before**: the data files (layout, mapping, profiles, state) and the current app (driver 24) copied to
  `~/GDHub-rollback/pre-d8-<MMDD-HHMM>/`.
- **The swap**, the repo's procedure (receiver-takeover-plan §7.1) with N = 24, N+1 = 25:
  - U1 `scripts/engine-agent.sh uninstall`;
  - U2 quit GDHub;
  - U3 `scripts/build-xcode.sh --release --no-open` (build 25, installs the app);
  - U4 `open /Applications/GDHub.app --args --dev-terminate-driver` (the in-app GUI submits the replacement);
  - U5 wait for `systemextensionsctl list` to show 0.1.0/25 activated enabled and the log line "GDHub: root start build 25"; if
    not within 2 minutes, a reboot;
  - U6 the controller power-cycled so the new tap attaches, then L1;
  - U7 quit GDHub, `scripts/engine-agent.sh install`, open GDHub.
  Then the data files compared with the copies (`cmp`), and the engine watched for 30 s (runs = 1, no new crash report). A replace
  needs no approval in System Settings (measured A2).
- **Undo**, the repo's RB1–RB7: engine agent out, quit, put the archived app back with `ditto`, open it with
  `--dev-terminate-driver`, check the log shows the replace 25 → 24 and `systemextensionsctl` shows 24 enabled (a lower build is
  accepted, measured A23), power-cycle and L1, engine agent back.
- **The owner's hands**: being there for the swap (the controller is given back for a moment, U6's power cycle), the Keyboard
  Setup Assistant once if it shows, and a reboot if macOS asks.

## Tests

- **Unit** (no hardware): the report builders (modifier bits, the reserved byte, the bitmap, modifier-only chords, two reports per
  edge, media last-wins, buttons 1–5, moves split and clamped, wheel); the sink's held state (two outputs holding one key; all-up
  on stop); the poster's gate on each path; a path change mid-hold; the journal `{path, held}` replay; `keysPath`; the sleep
  release through the driver sink without a deadlock; the registry's new slots and owner release (`DextCoreRegistryTests`); the
  per-slot watchdog with the pad LIVE; hello capabilities (`DextClientCapabilityTests`); queue ranks (`DextSourceRulesTests`).
- **Measured on this Mac after the swap (D8c), no hands needed**:
  1. `hidutil list` shows 1209:4744 and 1209:4745 with the HID event driver attached; whether the Keyboard Setup Assistant shows.
  2. The engine's test types `gdhub` into TextEdit and moves the pointer (the distance is recorded; acceleration changes it).
  3. A new Developer op holds a test key in the engine: `kill -STOP` on the engine (then `-CONT`), the key let go within 2.25 s,
     with the pad driven by the engine and again by the tap (live). Hold a key, sleep the Mac, wake: nothing held.
  4. Keys by position (above); the wheel's direction; a held key's repeat in TextEdit.
  5. Logi Options+, iCUE and Razer leave the new devices alone; the trackpad still works; the two mouse settings above.
- **The owner (D8e)**, keys and mouse, picker row 24, **version 3**, every place with every outcome listed: TextEdit; a password
  field (Secure Input); **a GeForce NOW game, in the stream**; the same game after GDHub's engine restarts while the stream runs;
  Notepad in Shadow. Then the owner's own check in play: SAX left → 1 in Dune Awakening in GeForce NOW.

## Phases

| # | Phase | Done when | Status |
|---|---|---|---|
| 1 | D8a Driver: the input class, slots 1 and 2 in the registry, root and user client, per-slot watchdog, capabilities (branch) | Dext and core tests green; build check passes for driver 25 (not installed) | ✅ done 2026-12-01: tests 2356 + 200, build check passed (branch) |
| 2 | D8b Engine: `DriverHIDSink`, the queue hand-off, `keysPath`, the gate, path changes and the journal, the heartbeat, the test-key op; the strip line and Driver menu lines (branch) | Tests green | ✅ done 2026-12-01: tests 2426 + 200, build check passed (branch) |
| 3 | D8c Merge, install driver 25 (U1–U7, compare, crash watch) and measure 1–5; set the country code | Devices up; TextEdit typed; stuck-key release, sleep, keys by position, wheel and repeat measured | ✅ done 2026-12-01 19:41–19:49: driver 25 in, devices up, the owner: "Works in both" (Notes and a GeForce NOW game) |
| 4 | D8d Pointer speeds and wheel tuned in the engine (no driver change), row 24 v3 built | Tests green; installed app-only | ▶ current |
| 5 | D8e The owner: row 24 v3; Dune Awakening in GeForce NOW during play | The owner's answers recorded | planned |
| 6 | D8f Results, docs (driverkit-dext-design §4.7 and §9, T11 pointing here), HANDOFF | Committed and pushed | planned |

Models (the owner's rule): dext C++ sonnet/high; Swift sonnet/medium (the queue hand-off and path changes sonnet/high); builds and
test runs haiku/low; opus/high only for a dext bug sonnet cannot fix. One implementer at a time.

## Risks

- **GeForce NOW may still not read it** (it might pick keyboards by class or transport). D8e says so; then its log shows which
  devices its HIDKeyboardManager opens, and the posted-events path stays as fallback meanwhile.
- **The pointer feel** (acceleration) and the wheel: tuned in the engine in D8d.
- **Keyboard Setup Assistant** once (Skip, then the measured type).
- **Another driver grabs the devices** (Logi Options+, iCUE, Razer installed): measured in D8c.
- **The swap needs a reboot** if the old driver does not stop (R14).
- **A crash in the new class** takes the pad and the tap down too (one process): small class, core tests, rollback ready.
- **Secure Input** (password fields): a device's keys are believed to reach them as a real keyboard's do; measured in D8e.

## Questions for the owner

None.

## Built

- **D8a (2026-12-01)**: one class `GDHubVirtualInput` for both devices; it reads its slot from its own property table (`GDHubSlot`
  1 or 2 in `GDHubKeyboardProperties` / `GDHubPointerProperties`), so both can be made at once; registry slots 1 and 2 (never
  pinned; `gdhr_release_owner_all`), the root's `CreateInput`/`DestroyInput`, the user client per slot (create before the orphan
  path), the watchdog per slot in the core (`gdh_wd_due`), hello's capability bits. No selector or protocol change. For D8b:
  `createDevice` answers NotReady when the device has not started yet (nothing kept: retry); post lengths 31 and 3 (keyboard),
  8 (mouse). Measured at the install (D8c): that a made device carries `GDHubSlot` (log "input start: slot …"), and whether
  `SetPowerState` reaches it (no `JoinPMTree`, as the pad).
- **D8b (2026-12-01)**: `DriverHIDIdentities.swift` (the two specs, country code 32 as one constant, the report builders),
  `DriverHIDSink.swift` (counts of what is down, two reports per chord edge only when the modifiers change, an outbox handed to
  `vhidQueue` with `async` only, `drainPending()` at sleep), `KeyDevices.swift` (slot 1 then 2 after each connect, NotReady retried
  5 × 100 ms, made again 1 s after a failed heartbeat, all-up then destroy at stop). The poster's routes per held output, the gate
  "driver path or permission", the journal schema 2 `{path, held}`, the core's one heartbeat, `keysPath`, the "Hold a test key
  for 10 s" Developer item (F18), the strip line and the Driver menu's Keyboard and Mouse lines. While the devices are not up yet
  and the permission is there, keys go as events meanwhile (`keysPath` still says `waitingForDriver`).
- **D8c, installed 2026-12-01 19:38–19:41** (main at e1d50d8; backup and the driver-24 app in
  `~/GDHub-rollback/pre-d8-1201-1938/`): U1–U5 replaced driver 24 by 25 in 5 s, no approval asked ("replacing dext 24 -> 25");
  the tap was attached before and after the owner's power-cycle (L1: `if3-child=GDHubReceiverTap`); U7 engine back, connected to
  build 25, runs = 1 for 30 s, no new crash report (app or driver), layout, mapping and profiles unchanged. Measured:
  1. `hidutil list`: "GDHub Virtual Keyboard" 1209:4744 (usage 6) and "GDHub Virtual Mouse" 1209:4745 (usage 2), each with
     `AppleUserHIDEventDriver` attached, as `GDHubVirtualInput` (so a made device does carry `GDHubSlot`); the engine's status
     `keysPath: driver`, keyboard on, mouse on. **No Keyboard Setup Assistant** appeared (country code 32).
  2. The keyboard's own counter (`DebugState InputReportCount` in ioreg): the Developer "Hold a test key for 10 s" (F18) added
     exactly 2 reports (down, up).
  3. Stuck key: the test key held, the engine stopped with `kill -STOP` for 4 s, then resumed: the keyboard got one more report
     than the plain run (1 at creation, down, **the driver's all-up during the stop**, the engine's re-send on resume, up). The
     exact release time is not measured: the Release driver writes no log lines.
  4. **The owner, 19:49**, Dune Awakening on (SAX left sends 1), SAX left in Notes and in a GeForce NOW game: **"Works in
     both"**. The reason for D8 is met: a GeForce NOW stream reads GDHub's keys from its keyboard device.
  Still to measure (they need the owner's screen; moved to D8d): keys by position (§ and `), the wheel's direction, a key held
  across Mac sleep, a held key's repeat in a text field, other mouse software and the trackpad.
- **D8d, row 24 v3 (2026-12-01)**: keys and mouse, 13 steps: TextEdit (`postTestInput`, then how big the pointer's square was),
  keys by position (`postTestKeys`: usages 0x35, space, 0x64 → "§ space `" or "` space §"), the wheel (`postTestWheel`: five steps
  up → which way the page moved), a password box, a GeForce NOW game, Notepad in Shadow. The reader gives seven lines for v3 and
  still reads v1 and v2. Tests 2433 + 202; build check passed. The pointer speeds are tuned from the square's size and the owner's
  play, not before.
  Installed app-only 2026-12-01 21:57 (driver stays 25; engine steady; data unchanged; keysPath driver).

## Answers

2026-12-01 18:34, on plan v2: **"Approve"**.
