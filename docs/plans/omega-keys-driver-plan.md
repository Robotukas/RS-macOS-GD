# The Omega receiver's keyboard through GDHub's driver (Plan K)

The owner asked for this plan on 2026-12-10 at 10:02 ("Yes, plan the driver"), after O7m's install. Nothing under `Dext/`, top-level `Shared/` or project.yml's driver block changed until the owner approved it (2026-12-10 13:09, "K1, then all of K and L"; see the end of this file).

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
| K1 | The claim's checks, first as a throwaway probe (built, never signed), then **K1b: inside GDHub's own driver** (driver build 27, installed 2026-12-11; the owner's run 12:19–12:35): does the claim win, decline, read and hide the keys? **Yes** (results below) | shipped ✅ |
| K2 | The real claim, off by default; the engine feed, mux and status | ▶ current |
| K3 | On by default, plus the status wording (after a mockup) | planned |
| K4 | Passthrough when GDHub is gone (the owner decides) | planned |
| K5 | Results in the protocol doc, omega-plan.md and HANDOFF | planned |

### K1, the claim's checks

First a throwaway driver, `com.interlinked.gdhub.KeysProbe` (as T0), which could not be signed (see "K1b as built"); now the same checks inside GDHub's own driver. They answer:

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

If Q1 or Q3 fails, the next step is Plan S: a seize from the driver's `IOHIDInterface` open.

- Build: the normal `scripts/build-xcode.sh`; the driver's source hash now covers the keys files (they are the real driver's).
- **The owner:** one driver install, asked first, as for any driver build (an approval in System Settings ▸ Login Items & Extensions ▸ Driver Extensions only if macOS asks), then about 20 minutes of presses and off/on from the saved Developer template. The K1 checks need no separate removal: the keys driver stays, inert, until the engine arms it.
- **Size:** about 1–1.5 days (K1), plus half a day to move it (K1b).

#### K1b as built (2026-12-10; compiled and checked, nothing installed or activated)

**Why it moved.** K1 (ad31743) built a separate throwaway driver, `com.interlinked.gdhub.KeysProbe`. A new bundle id needs a new DriverKit provisioning profile, and Xcode could not get one: its saved Apple login was rejected, and the owner does not want to sign in again. GDHub's own driver, `com.interlinked.gdhub.VirtualHID`, already has a cached development profile (valid to 2027-11-08) that grants `com.apple.developer.driverkit.transport.usb: [{idVendor: "*"}]`. Proven on 2026-12-10: adding exactly that entitlement to the real driver and running `scripts/build-xcode.sh --check` signed and passed with the cached profile and no login. So K1 became the first slice of K2's driver part, and the separate probe is **removed** (`Probe/`, `Xcode/probe/`, `Xcode/keys-probe-build`, `build-xcode.sh --probe*`, `dext-log.sh --probe`, the probe's activation requester and `GDHub --dev-keys-probe-dext`).

- **Entitlement:** `com.apple.developer.driverkit.transport.usb` = `[{idVendor: "*"}]` (a **string** `*`, exactly the profile's value) in `Dext/GDHubVirtualHID/GDHubVirtualHID.entitlements` and project.yml. `build-xcode.sh`'s `verify_build` requires the key in the signature and in the profile and reads the value back from both. Nothing else in the entitlements changed. The personalities still match vendor 6940 only; the entitlement's wildcard is the profile's, not a wider claim.
- **Process 2:** a new root, `GDHubKeysRoot` (`IOUserResources`, its own `IOMatchCategory` `<bundle id>.keys`, `IOUserServerName` `<bundle id>.keys`), runs in a second driver process, apart from the virtual pad, keyboard, mouse and tap, whose personalities and code are untouched. Whether macOS really starts a second process from one bundle is Q2 and Q11.
- **Personalities:** `GDHubReceiverKeysIf1` and `GDHubReceiverKeysIf5` (`IOUSBHostInterface`, class `GDHubReceiverKeys`, 1B1C:3A2A only, configuration 1, interface 1 / 5, `IOProbeScore` 50, all integers, the `.keys` server name, no `IOMatchCategory`). The driver now has exactly its old two personalities plus these three.
- **Files** (all in `Dext/GDHubVirtualHID/`): `GDHubKeysRoot`, `GDHubKeysUserClient`, `GDHubReceiverKeys`, `GDHubKeysState.cpp`, `GDHubKeys.h`, `GDHubKeysProtocol.h` (K2's names; K2 adds the plain-C `Core/GDHubKeysCore` and the engine feed on top). The Swift side keeps K1's names (`KeysProbeProtocol`, `KeysProbeClient`, `KeysProbeCLI`, `DevKeysProbeRunner`), because the engine-side K2 names (`ReceiverKeysClient`, `DriverKeyboardFeed`) are a different thing.
- **Arm and decline:** each interface's `Start` claims only when the keys root says ARMED; otherwise it declines with `kIOReturnUnsupported` after undoing the super `Start` (the tap's pattern), so Apple's driver gets interface 1 and nothing gets interface 5, exactly as today. ARMED is **off** after every driver launch (the state is zero at load). `build-xcode.sh --keys-decline` builds with `GDHUB_KEYS_DECLINE=1`: every `Start` declines. That is Plan K's rollback. It is a different binary from the same sources, so it is never `--same-build`, its source hash carries the flag, and the build reads the flag back from the built driver.
- **Read only:** `Open`, `CopyConfigurationDescriptor` (the host's cached copy), the interrupt IN endpoint (address, `bInterval`, `wMaxPacketSize` recorded), `CopyPipe(IN)`, 1 to 4 buffers, `AsyncIO` resubmitted from the completion. Never an OUT pipe, `DeviceRequest`, `ClearStall`, `SelectAlternateSetting`, SET_IDLE, SET_PROTOCOL or GET_DESCRIPTOR. Nothing is sent to the controller. No allocation and no log on the completion path.
- **Counters:** per report ID, lengths, inter-arrival min / max / mean (plus a histogram), the last packet per report ID, errors by code, `Start` / `Stop` / power events, and the keys process's CPU time.
- **User client** (on the keys root): the same Team-ID check as `callerIsGDHub` (`hello`), then `arm` (1 to 4 reads in flight), `disarm`, `status` (2688 bytes), and `terminate` (kept because the real driver has the same devTerminate pattern; it is DEBUG-only and does not reach process 1, so K2 should make the main driver's devTerminate end both). **No crash selector**, here or anywhere in `Dext/` (a source test pins it): the owner's crash word was for the probe only, so **Q15 stays open**.
- **Talk to it:** `GDHub --keys-probe status | watch | arm | disarm | terminate` (the signed copy in /Applications), or the Developer row "Driver probe: who gets the receiver's keys" (the last row of the Omega's list; its steps are consent, controller on, arm, off/on, side buttons, paddles, G-keys, touch, stick, A, then the TextEdit, volume, SteelSeries and GeForce NOW questions, optional sleep and wake, disarm, off/on, done). Logs: `scripts/dext-log.sh` (both driver processes) or `--keys`.
- **What the owner must know before the row:** while the keys driver is armed and holds the interfaces, GDHub's own mapping and pad output stop too (the engine loses interface 1's keys and interface 5's pad); they come back after disarm plus a controller off/on.
- **Not installed.** The next driver install is asked first (the takeover plan's U1–U7), as a new build number; the new files must be tracked in git before a real build (the source hash refuses untracked files under `Dext/`).

#### K1b installed (2026-12-11 07:44, build 26; 11:16, build 27)

- **Build 26:** installed by §7.1 U1–U7 after an independent pre-install review (verdict: install, with notes). `activated enabled` 5 s after U4; macOS asked for no approval. Two driver processes (Q2). The engine reconnected and drives the Omega; interface 1 stays on Apple's `AppleUserHIDDevice` and interface 5 on the engine's user-space open (the keys driver is disarmed); the owner's files equal their copies.
- **The fault:** the first status call killed the keys process (Q15). Nothing in daily use calls it; the template does, so the owner's run waits for build 27.
- **Build 27 (installed 11:16, the owner's "Install now" at 11:13):** status sends CPU 0 and uptime from `mach_absolute_time`; `--dev-terminate-driver` also terminates the keys root (the review: devTerminate ends only the first process, and an old keys root would keep the `.keys` match category until a reboot). Before U4 of 26 → 27 nothing else is needed: the build-27 app's U4 ends both of build 26's processes.
- **Build 27 install, checked:** backup `pre-k1c-1211-1114`; U4 at 11:16:00, `0.1.0/27 activated enabled` after 6 s with no approval prompt, and both driver processes new (build 26's two ended, so the terminate of the keys root works). The engine ran 30 s with runs = 1, the strip helper stayed up, no new crash report. The owner's files equal their copies; one app copy. `--keys-probe status` now answers ("not armed", neither interface started since launch) and the keys process kept its pid.
- **The controller was off, not the switch** (the owner, 12:05: "it was always on PC mode, but it was off"). With the switch on PC, the receiver re-enumerates as **3A29 with interfaces 0–4 when the controller goes off** (07:54:45: the engine's interface 5 read ended, the receiver's keyboard interface went away) and as **3A2A when it links again** (12:05:54). So 3A29 alone does not mean the PlayStation position. Build 27's engine opened interface 5 at 12:05:54 and drives the pad since 12:05:56 (engine pid unchanged since the install); its `refused` count (about 1,600 at link-up) is the receiver's other message types, as this morning.
- **Open from the review, not in 27:** an arm survives the app going away (each call opens and closes its own connection, so a disarm on client Stop would undo every arm at once); the app or engine should disarm a stale arm at launch (K2). Mac sleep while armed may leave the interfaces held but silent until an off/on (Q6/Q17).

#### K1 results (the owner's run of the driver's row, 2026-12-11 12:19–12:35, driver build 27)

- **The run:** saved as `dev-runs/2026-12-11T12-19-06_none_omega-keys-probe.json` in the data folder (complete; an earlier start at 12:09 stopped at step 5). Armed at step 3, the owner's off/on at step 4 (off 12:10:02); the driver claimed both interfaces at the link (12:10:21) and held them until the second off/on (off 12:34:34). The driver's own counts were also read every 2 s from the shell (`.build/k1c-run-poll*.log`, not committed).
- **The template's fault:** every listen step after the claim waited for reports that only the driver got, so the owner skipped steps 5–11 and 16–18 ("I can't finish test in that case"). The asks still answered Q5. The template is fixed in K1d (row version 2: no listen step while the driver holds, the disarm rides on the second off/on, SteelSeries and the TextEdit questions replaced by GDHub-mapping questions; a test forbids a listen step between the two off/ons). K1d is in the source only; it reaches the app with the next install. The `disarm` step's op ran on entry though the step never started; the shell disarm at 12:26 was the same thing a second time.
- **The owner's answers while held:** typing "Nothing was typed" (says little: the G-keys send F13–F23 now); volume "did not change"; GeForce NOW "controler buttons do not send any signal"; SteelSeries: "Why SteelSeries is here? This controller is not related to SteelSeries" (K0 had found SteelSeries GG and Engine reading interface 1; the step is removed). After the release: "Done, it came back", "Back as it was".
- **Verdict:** the claim works as Plan K needs. K2 goes ahead; Q13's CPU is the one number to bring down.

| Q | Question | Result |
|---|---|---|
| Q1 | Does the USB match win interface 1, and only it? | **Yes** (build 27, 2026-12-11). Not armed (12:05:54): offered interfaces 1 and 5 only, before Apple's driver, and declined both. Armed (12:10:21): claimed both and held them 24 min until the controller went off (12:34:34); `ioreg` had no Apple HID device on interface 1 meanwhile |
| Q2 | Does a second server name give a second process? (the pid in `--keys-probe status` against the driver processes `ps -axo pid,comm` lists, look for VirtualHID) | **Yes** (build 26, 2026-12-11 07:44): kernelmanagerd launched `com.interlinked.gdhub.VirtualHID.keys` as its own process (07:44:04) beside the main one (07:44:05); one main process, one keys process |
| Q3 | Are packets the same as under Apple's driver (report IDs 1/2/3 first, lengths, rates) without SET_IDLE or SET_PROTOCOL? | **Partly:** with no SET_IDLE or SET_PROTOCOL sent, interface 1 gave report 1 (key list, 17 bytes, 396 in the run) and report 2 (touch, 15 bytes, about 850 a second, gap min/mean/max 0.5/1.2/8 ms). Report 3 (consumer) never came: no key the owner pressed sends it with the F-key settings. Byte-for-byte equality with Apple's driver is for K2's feed |
| Q4 | Does a declined `Start` hand the interface to Apple's driver? | **Yes** (build 27, 2026-12-11 12:05:54, not armed): after both declines interface 1 went to Apple's `AppleUserHIDDevice` and the engine's keyboard open succeeded (shared), and interface 5 was free for the engine's user-space open (success, IN 0x84); the pad drove 2 s later. No replug was needed |
| Q5 | While held: no `hidutil` keyboard, TextEdit gets nothing, the volume does not move, SteelSeries loses it, GeForce NOW gets no side-button key? | **Yes** for all asked: nothing typed, the volume did not move, GeForce NOW got nothing ("controler buttons do not send any signal"), and GDHub's own engine got nothing (Omega disconnected 12:10:02–12:34; its keyboard interface gone; its interface 5 open refused). SteelSeries not asked (the step is removed); `hidutil` not checked |
| Q6 | What happens on controller off/on and on Mac sleep/wake? | **Off/on, yes:** armed, the next link was claimed; held through the steps; switching off released both cleanly (one stop each; one "not ready" and one aborted read on the way out, no crash); disarmed, the next link was declined and Apple's driver and the engine took it. **Mac sleep/wake:** not run (the owner skipped the optional step) |
| Q7 | Does deactivating give Apple's driver back without a replug? | **Yes:** disarm plus one off/on gave interface 1 back to Apple's driver and interface 5 to the engine (12:34:5x), with no replug and no driver deactivation; the engine drove again with keys (64 key changes by 12:36). The owner: "Back as it was" |
| Q8 | Does self-terminate not rematch? | Not run (K1b has `terminate` but the row does not use it; `--dev-terminate-driver` at the 11:16 install ended the keys root and no old match stayed) |
| Q9 | Does a USB match win interface 5, and does its IN pipe stream under a driver without a start message? | **Yes:** under the driver interface 5's IN pipe streamed with nothing sent to the controller: 1.44 million 20-byte messages (byte 0 = 0), mean gap 1.0 ms (min 12 µs, max 8 ms). Open: the engine counts about 1,600 other messages at each link-up (`refused`), the driver's histogram showed none |
| Q10 | Can both claims share one queue, and in what order and with what latency? | Not measured (each interface has its own completion path in K1b); for K2 |
| Q11 | Does a second server name give a second process? Can process 2 create virtual HID devices? (this build answers only the first half: process 2 makes no virtual device) | First half **yes**, as Q2. Second half open for L |
| Q12 | A second GDHub keyboard: Keyboard Setup Assistant, GeForce NOW, modifiers across keyboards? (not testable by K1b; stays open for K2) | |
| Q13 | CPU at about 490 XInput and 900 touch completions a second | **About 10 % of one core while holding:** the keys process used 143.7 s of CPU in 81 min, almost all during the 24 min 13 s hold (about 1,850 completions a second: 850 touch + 1,000 pad); 0.0 % at rest (`ps -o %cpu,time`, 12:37). The main process: 13 s in the same time. K2 should trim the per-packet work (the status histograms and gap timing) |
| Q14 | A shared-memory mirror ring (not testable by K1b; stays open for K2) | |
| Q15 | What a driver crash does | **Seen once, by accident** (build 26, 2026-12-11 07:44:45): the first `--keys-probe status` SIGKILLed the keys process (getrusage, reached through `clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)`, is forbidden by DriverKit's sandbox). macOS started a new keys process at once; the main process (pad, keyboard, mouse, tap) kept running and the engine kept driving. Fixed in build 27 (no CPU-time call; a source test forbids clock_gettime, rusage and proc_ calls in the driver); after its install (11:17) the status call returned and the keys process kept its pid |
| Q16 | `bInterval`, `wMaxPacketSize`, endpoint address, and the reads that must be outstanding (1 to 4 buffers) | **Read at the declined Start** (build 27, 12:05:54): interface 1 IN 0x82, interface 5 IN 0x84, both 1 ms interval and 32-byte max packet. The reads in flight are set by the arm (1 to 4), to be tried in the owner's run |
| Q17 | Sleep and wake order | Not run (no sleep in the run) |
| Q18 | Do the claims run with no client connected? | **Yes:** the claims read on with no client connected (every status call opened and closed its connection; the counts grew between) |
| Q19 | Does the engine's own open of interface 5 fail cleanly while the driver holds it? | **Yes:** the engine's IOUSBHost open of interface 5 failed cleanly ("still held by GDHubReceiverKeys"), retried about every 1.5 s (960 tries), and succeeded at the first link after the release |
| AMFI | Does macOS accept `idVendor 6940` against the profile's `"*"`? | **Moot:** the entitlement now equals the profile's `*`, so there is nothing to compare (K1b) |

### K2, the claim, off by default

- **Driver:**
  - `GDHubKeysRoot`, `GDHubKeysUserClient`, `GDHubReceiverKeys`, `GDHubKeysProtocol.h` and the `GDHUB_KEYS_DECLINE` build exist since K1b (read-only, counting); K2 adds the pushes to the engine on top of them;
  - plain-C `Core/GDHubKeysCore` (gate decision, dedupe, push packing, snapshot, read-error policy), tested through SwiftPM's `GDHubDextCore`.
- **Engine:** `ReceiverKeysClient`, `DriverKeyboardFeed`, `KeyboardSourceMux`, `KeyboardReportDecoding`, the firmware check, and `omegaKeysPath` (shared by default; Developer can set driver).
- **Tests:**
  - core: the gate's truth table, dedupe, push words against the Swift parser (golden), snapshot, gap replay;
  - personality pins: exactly the old two plus the three of K1b (K1b already pins them), the tap and root unchanged;
  - entitlement: `transport.usb == [{idVendor: "*"}]` (a string; K1b already pins it);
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
| Build | A `GDHUB_KEYS_DECLINE=1` build: `scripts/build-xcode.sh --keys-decline` (a new build number; never `--same-build`) |
| Full | The takeover plan's RB1–RB7, ending both driver processes. Interface 1 returns to Apple at deactivation (K1 Q7) or at the next off/on |

## Risks

**What could rule the route out**, each answered by K1:
- Apple's class driver keeps interface 1 whatever the score (Q1).
- A declined `Start` leaves interface 1 driverless (Q4). *Not so: measured 2026-12-11 12:05, Apple's driver took it at once.* The gate would then have to become "always claim, with passthrough" (Plan D).
- ~~macOS rejects `idVendor 6940` against the profile.~~ Moot since K1b: the entitlement equals the profile's `*`.

**Other risks:**
- The receiver may need SET_IDLE or SET_PROTOCOL to report as today (Q3). Nothing is sent without the owner's word.
- A pipe stall. The status says "switch off and on"; there is no clear-stall without the owner's word.
- Notification drops at 900/s are covered by the snapshot replay.
- SteelSeries GG loses the receiver's keyboard while the driver holds it. That is intended: it is one of the programs that saw the raw keys.

**Lasting constraints:**
- `transport.usb` for another vendor's ID exists only in a development profile, so GDHub stays personal-use and development-signed.

**Total:** K0–K3 about 6–7 working days, with one driver install for K1b's checks and one for K2 (or one, if K2 follows at once) and about an hour of the owner's hands. K4 adds about 2 days and one more driver update.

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
