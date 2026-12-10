# The Omega receiver's keyboard through GDHub's driver (Plan K)

The owner asked for this plan on 2026-12-10 at 10:02 ("Yes, plan the driver"), after O7m's install. Nothing under `Dext/`, top-level `Shared/` or project.yml's driver block changes until the owner approves it.

## Why

The paddles, side buttons and G-keys of the Omega reach the Mac as keys on the PC-position receiver's keyboard interface. That is USB 1B1C:3A2A, interface 1: HID page 1 usage 6, carrying report 1 (the key list), report 2 (touch) and report 3 (consumer).

GDHub silences those keys with `UserKeyMapping` (`KeyMute`). That reaches only clients of the macOS event system. Programs that read the interface themselves still receive the raw keys: the window server (Apple's game-controller keyboard path, which GeForce NOW uses), SteelSeries GG and SteelSeries Engine. The owner saw this as "does both" and "old values" in GeForce NOW.

O7m (4448292) tried an exclusive open from the engine. macOS refused it with "not privileged (0xe00002c1)": seizing a keyboard needs root. Everything else in O7m is in place and waits only for an exclusive source:
- GDHub sends every key itself: own keys left "as sent", G2/G4 volume, unowned keys;
- the Input monitor reads keys from the engine's mirror.

## Why not a copy of the Envision tap

The Envision tap (`GDHubReceiverTap`) sits on the `IOHIDInterface` and pushes out only Apple's event driver. Apple's `IOHIDDevice` above it stays, and every program reading that device keeps its data (receiver-takeover-plan.md:116). Today's `ioreg` shows both kinds of reader on the receiver:
- WindowServer is an `IOHIDEventServiceUserClient`. A tap would remove it.
- SteelSeries and GDHub are `IOHIDLibUserClient`s on the `IOHIDDevice`. A tap would not touch them.

## The route: claim USB interface 1 itself

GDHub's driver matches the receiver's **USB interface 1** (`IOUSBHostInterface`, vendor 6940, product 14890 only, configuration 1, interface 1), below Apple's `AppleUserUSBHostHIDDevice`. While it holds the interface, macOS builds no HID device for it: no event service, no `IOHIDLibUserClient`, nothing for any other program to open. No other program receives those keys.

What makes this possible, checked on this Mac on 2026-12-10:
- The installed driver's provisioning profile already grants `com.apple.developer.driverkit.transport.usb` for `idVendor "*"`, plus `transport.hid` and `family.hid.eventservice`. The profile is a development profile, valid to 2027-11-08 and renewable.
- Apple's USB HID personalities (`AppleUserUSBHostHIDDevice0/1`, "USBHostFamily Override Generic Keyboard") match only interface class and subclass, with `IOProbeScore 1`. That is the weakest USB match. A vendor + product + configuration + interface match is the most specific kind.
- Apple overrides its own class driver the same way ("AppleTopCase Override USBHIDDriver").

Rules for the driver:
- **It only reads.** It reads the interrupt IN endpoint and nothing else: no device request, no clear-stall, no alternate setting, no OUT pipe, no SET_IDLE, SET_PROTOCOL or GET_DESCRIPTOR. A source scan pins this.
- **It claims only when the engine has armed it** (`Start` gate):
  - armed for this vendor, product, interface, verified `bcdDevice` and descriptor length (356);
  - not terminating;
  - not a `GDHUB_KEYS_DECLINE` build.
  Otherwise it declines, and Apple's driver takes the interface exactly as today.
- **It runs in its own driver process.** It has a second server name, its own small root on `IOUserResources`, which runs from boot so the engine can arm it before the controller links, and its own user client. A fault in it cannot take down the Envision's tap, pad, keyboard or mouse. If K1 shows one bundle cannot run two processes, it goes in the existing process and loses the isolation.
- **Reports reach the engine** through the async completion path the engine already registers (`DextClient.swift:479-502`; dext side `GDHubVirtualHIDUserClient.cpp:651-665`; layout `OutputReport`, `DextProtocol.swift:518-540`). Each push carries:
  - the report ID, length and payload;
  - a sequence number;
  - the arrival time;
  - an instance nonce.
  On a sequence gap or a new nonce, the engine pulls a snapshot (the last report per ID) and replays it, so a lost key-down cannot stick.
- **The touch report** (about 900/s) is forwarded only when a significant byte changes. The engine sends the masks as data from the description's `touch` layout. Reports 1 and 3 are always forwarded.
- **Latency:** the path has the same number of crossings as today's HID path, an estimated 0.3 ms or less (measured in K2). The O7l debounce (10/30 ms) dominates either way.

## Engine side

- The descriptor guard and decode move out of `KeyListReader` into a shared `KeyboardReportDecoding`. `KeyListReader` keeps the IOHID open, and O7m's exclusive try stays.
- **`DriverKeyboardFeed` and `ReceiverKeysClient`.** The engine arms the driver, sends the dedupe masks, decodes pushes and resyncs. `KeyboardSourceMux` feeds `OmegaPad` from whichever source is open (they cannot both be open). With the driver source, `exclusive` is true, so O7l and O7m behave as tested: no key silence, GDHub types every key.
- **Descriptor without a HID device.** The 356 bytes are already committed (`scuf-omega/captures/desc_pc_if1_keyboard.hex`) and pinned (`GKeySourcesTests.swift:50-57`). The engine arms only for a `bcdDevice` it has seen in shared mode with that exact descriptor, so a firmware change falls back to shared by itself.
- **Policy:** the defaults key `omegaKeysPath` is `driver` or `shared`. It stays `shared` until K3.
- **Status:** `EngineDeviceStatus.keysSource` (driver or shared). The texts need a mockup first:

  | Situation | Text |
  |---|---|
  | Driver holds the keys | "Keys: GDHub only (driver)" |
  | Armed, but Apple holds the interface | "…the driver takes them at the next connect (switch the controller off and on)" |
  | Old driver | "…driver build N has no receiver-keys path" |
  | Firmware not verified | "…receiver firmware not checked yet" |
  | Read stalled | "Keys: stalled — switch the controller off and on" |

- **Fallback:** no driver, an older driver, or a decline means today's shared read and key silence. A bonus: the driver feed needs no Input Monitoring permission.

## Failure cases

| Case | What happens |
|---|---|
| Controller off/on | 3A2A disappears. The driver stops, and the pad lets go of everything. At the next link the gate decides again |
| Engine not running when the controller links | Not armed, so Apple's driver takes the interface, exactly as without GDHub |
| Engine crash or restart | The driver keeps reading. The engine reconnects, resyncs from the snapshot and carries on. Keys are missing only during the gap |
| Engine stopped while the driver holds the keys | Without K4, the keys are dead until the controller is switched off and on (the PC-position pad needs the engine anyway). With K4, after 5 s the driver shows the Mac a passthrough keyboard, so typing and volume work as without GDHub. It is removed, after a neutral report, when the engine returns |
| The keys driver process crashes | It is relaunched with empty memory, so it is not armed, so Apple's driver takes interface 1. The engine sees the new nonce and goes shared. The Envision is unaffected |
| Driver update | `devTerminate` ends both driver processes. Otherwise the old code would keep running until a reboot (T0 finding) |
| Envision at the same time | Separate process, match and user client. The Envision's code does not change |
| Mac sleep/wake | Reads are ignored while powered off and re-submitted on wake, or the gate runs fresh after a re-enumeration |
| Rollback to an older build | Removing the personality gives interface 1 back to Apple (K1 Q7), or else at the next off/on. An older engine opens shared |
| Developer rows that read interface 1 raw (Omega 8/9) | They ask for `omegaKeysPath=shared` and an off/on first |

## K0 facts (read-only `ioreg`, 2026-12-10 13:10, controller on, PC position)

| What | Value |
|---|---|
| Device | 1B1C:3A2A (vendor 6940, product 14890), `bcdDevice` 1026 (0x0402), `bcdUSB` 0x0200, full speed, one configuration (`bConfigurationValue` 1) |
| Interface 0 | HID 3/0/0, vendor page 0xFF42, 2 endpoints; Apple's `AppleUserUSBHostHIDDevice` (IOProbeScore 1); read by SteelSeries Engine and the GDHub app |
| Interface 1 | HID 3/0/0 (keyboard page 1 usage 6; reports 1 key list, 2 touch, 3 consumer), alternate 0, **1 endpoint** (interrupt IN); Apple's `AppleUserUSBHostHIDDevice` (personality `AppleUserUSBHostHIDDevice0`, `IOProbeScore` 1: class/subclass only); clients: WindowServer (event service), SteelSeries GG, SteelSeries Engine, the GDHub engine and app |
| Interfaces 2–4 | Audio (1/1/0, 1/2/0, 1/2/0), held by `usbaudiod` |
| Interface 5 | 255/93/1 (Xbox protocol), alternate 0, 2 endpoints: **0x84 interrupt IN, 32 bytes**; 0x03 interrupt OUT (never used); `UsbExclusiveOwner` = the GDHub engine (IOUSBHost, user space) |
| Interface 1's endpoint address, `bInterval`, `wMaxPacketSize` | Not in `ioreg`; K1 reads them from the configuration descriptor (`CopyConfigurationDescriptor`, host's cached copy, no bus traffic) |

## Phases

| # | Phase | Status |
|---|---|---|
| K0 | The owner's approval (2026-12-10 13:09, below); read-only facts with the controller on (above) | shipped ✅ |
| K1 | Throwaway probe driver: does the claim win, decline, read and hide the keys? | ▶ current |
| K2 | The real claim, off by default; the engine feed, mux and status | planned |
| K3 | On by default, plus the status wording (after a mockup) | planned |
| K4 | Passthrough when GDHub is gone (the owner decides) | planned |
| K5 | Results in the protocol doc, omega-plan.md and HANDOFF | planned |

### K1, the probe

A throwaway driver, `com.interlinked.gdhub.KeysProbe` (as T0), deleted afterwards. It answers:

| Q | Question |
|---|---|
| Q1 | Does the USB match win interface 1, and only it? |
| Q2 | Does a second server name give a second process? |
| Q3 | Are packets the same as under Apple's driver (report IDs 1/2/3 first, lengths, rates) without SET_IDLE or SET_PROTOCOL? |
| Q4 | Does a declined `Start` hand the interface to Apple's driver? |
| Q5 | While held: does `hidutil` lack the keyboard, TextEdit get nothing, the volume not move, SteelSeries lose it, and GeForce NOW get no side-button key? |
| Q6 | What happens on controller off/on and on Mac sleep/wake? |
| Q7 | Does deactivating give Apple's driver back without a replug? |
| Q8 | Does self-terminate not rematch? |
| — | Does macOS accept `idVendor 6940` against the profile's `"*"`? |

If Q1 or Q3 fails, the probe tries Plan S: a seize from the driver's `IOHIDInterface` open.

- Build: `build-xcode.sh --probe` returns, with the source hash scoped to the driver.
- **The owner:** one approval in System Settings ▸ Login Items & Extensions ▸ Driver Extensions, about 20 minutes of presses and off/on from a saved Developer template, then the probe's removal.
- **Size:** about 1–1.5 days.

#### K1 as built (2026-12-10; nothing installed or activated yet)

- **Sources:** `Probe/GDHubKeysProbe/` (outside `Dext/` and `Shared/`, so the real driver's source hash and tests never see them); project spec `Xcode/probe/project-probe.yml` (includes `project.yml` unchanged); version in `Xcode/keys-probe-build`.
- **Personalities:** `KeysProbeIf1` and `KeysProbeIf5` (1B1C:3A2A, configuration 1, interface 1 / 5, IOProbeScore 50, all integers), `KeysProbeRoot` (server name `.claim`, shares the interfaces' process) and `KeysProbeSecond` (server name `.second`, Q2/Q11). Entitlement `transport.usb: [{idVendor: 6940}]`.
- **Build:** `scripts/build-xcode.sh --probe` (a same-build of the production driver; `--check` for the compile-and-verify run, `--probe-decline` for the always-declining variant). A build without `--probe` never embeds the probe.
- **Activate / remove:** `GDHub --dev-keys-probe-dext activate|deactivate` (approve once in System Settings ▸ Login Items & Extensions ▸ Driver Extensions).
- **Talk to it:** `GDHub --keys-probe status | watch | arm | disarm | terminate | crash --yes-crash-the-probe`, or the Developer row "Driver probe: who gets the receiver's keys" (the last row of the Omega's list). Logs: `scripts/dext-log.sh --probe`.
- **Selectors:** hello (Team ID check), arm (1 to 4 reads in flight), disarm, status (2688 bytes), crashOnce (magic argument), terminate.

#### K1 results (to be filled after the owner's run)

| Q | Question | Result |
|---|---|---|
| Q1 | Does the USB match win interface 1, and only it? | |
| Q2 | Does a second server name give a second process? | |
| Q3 | Are packets the same as under Apple's driver (report IDs 1/2/3 first, lengths, rates) without SET_IDLE or SET_PROTOCOL? | |
| Q4 | Does a declined `Start` hand the interface to Apple's driver? | |
| Q5 | While held: no `hidutil` keyboard, TextEdit gets nothing, the volume does not move, SteelSeries loses it, GeForce NOW gets no side-button key? | |
| Q6 | What happens on controller off/on and on Mac sleep/wake? | |
| Q7 | Does deactivating give Apple's driver back without a replug? | |
| Q8 | Does self-terminate not rematch? | |
| Q9 | Does a USB match win interface 5, and does its IN pipe stream under a driver without a start message? | |
| Q10 | Can both claims share one queue, and in what order and with what latency? | |
| Q11 | Does a second server name give a second process? Can process 2 create virtual HID devices? (the probe answers only the first half: it makes no virtual device) | |
| Q12 | A second GDHub keyboard: Keyboard Setup Assistant, GeForce NOW, modifiers across keyboards? (not testable by this probe; stays open for K2) | |
| Q13 | CPU at about 490 XInput and 900 touch completions a second | |
| Q14 | A shared-memory mirror ring (not testable by this probe; stays open for K2) | |
| Q15 | What a driver crash does (the one allowed crash of the probe) | |
| Q16 | `bInterval`, `wMaxPacketSize`, endpoint address, and the reads that must be outstanding (1 to 4 buffers) | |
| Q17 | Sleep and wake order | |
| Q18 | Do the claims run with no client connected? | |
| Q19 | Does the engine's own open of interface 5 fail cleanly while the driver holds it? | |
| AMFI | Does macOS accept `idVendor 6940` against the profile's `"*"`? | |

### K2, the claim, off by default

- **Driver:**
  - `GDHubKeysRoot`, `GDHubKeysUserClient`, `GDHubReceiverKeys`, `GDHubKeysProtocol.h`;
  - plain-C `Core/GDHubKeysCore` (gate decision, dedupe, push packing, snapshot, read-error policy), tested through SwiftPM's `GDHubDextCore`;
  - a `GDHUB_KEYS_DECLINE` build.
- **Engine:** `ReceiverKeysClient`, `DriverKeyboardFeed`, `KeyboardSourceMux`, `KeyboardReportDecoding`, the firmware check, and `omegaKeysPath` (shared by default; Developer can set driver).
- **Tests:**
  - core: the gate's truth table, dedupe, push words against the Swift parser (golden), snapshot, gap replay;
  - personality pins: exactly four personalities, the tap and root unchanged;
  - entitlement: `transport.usb == [{idVendor: 6940}]`;
  - `build-xcode.sh` checks for the new keys;
  - source rules: nothing sent, IN only, nothing allocated or logged on the hot path, the stop order;
  - engine: `OmegaExclusiveTests` through the feed; mux; arm policy; descriptor SHA; old driver means shared unchanged; `EngineIsolationTests` unchanged.
- **Install** (the takeover plan's U1–U7):
  1. data backup;
  2. both driver processes ended;
  3. approval in System Settings if macOS asks;
  4. controller off and on;
  5. 30 s crash watch;
  6. "1. Full check" on the Envision.
- **The owner:** template "Omega 15. Keys only through GDHub". Developer sets driver; then off/on, TextEdit, volume, SteelSeries, GeForce NOW and trackpad shifters; then back to shared.
- **Size:** about 3 days.

### K3, on by default

App-only, `--same-build`. A mockup of the status texts comes first. Templates: "Omega 16. Off/on and sleep" and the GeForce NOW check. Size: 0.5–1 day.

### K4, passthrough when GDHub is gone (optional)

- After 5 s without the engine, the driver shows the Mac a passthrough keyboard (GDHub's own ids, so GDHub never matches its own copy). It is removed when the engine returns.
- Template: "Omega 17. Engine away".
- Size: about 1.5–2 days, and one more driver update.

## Rollback

| Level | How |
|---|---|
| No rebuild | `omegaKeysPath=shared`, then switch the controller off and on |
| Build | A `GDHUB_KEYS_DECLINE=1` build |
| Full | The takeover plan's RB1–RB7, ending both driver processes. Interface 1 returns to Apple at deactivation (K1 Q7) or at the next off/on |

## Risks

**What could rule the route out**, each answered by K1:
- Apple's class driver keeps interface 1 whatever the score (Q1).
- A declined `Start` leaves interface 1 driverless (Q4). The gate would then have to become "always claim, with passthrough" (Plan D).
- macOS rejects `idVendor 6940` against the profile.

**Other risks:**
- The receiver may need SET_IDLE or SET_PROTOCOL to report as today (Q3). Nothing is sent without the owner's word.
- A pipe stall. The status says "switch off and on"; there is no clear-stall without the owner's word.
- Notification drops at 900/s are covered by the snapshot replay.
- SteelSeries GG loses the receiver's keyboard while the driver holds it. That is intended: it is one of the programs that saw the raw keys.

**Lasting constraints:**
- `transport.usb` for another vendor's ID exists only in a development profile, so GDHub stays personal-use and development-signed.

**Total:** K0–K3 about 6–7 working days, with two driver installs (probe and K2) and about an hour of the owner's hands. K4 adds about 2 days and one more driver update.

## Alternatives, if K1 rules Plan K out

| Plan | What it is | Trade-off |
|---|---|---|
| S | The Envision tap's code with a seize on the receiver's `IOHIDInterface` | Unverified that the kernel honours a driver's seize against `IOHIDLibUserClient`s |
| D | Always claim, and show the Mac a passthrough copy unless the engine takes the keys | Passthrough on the critical path from day one |
| Privileged helper | A root `SMAppService` daemon that seizes from user space | Not DriverKit; a root process, approved in Login Items |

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
