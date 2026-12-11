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
- **Status:** `EngineDeviceStatus.keysSource` (driver or shared). The texts need a mockup first (K2's is `docs/mockups/k2-keys-status.html`, which also covers shared by choice, new firmware, the engine away and the controller off):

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
| K2 | The real claim of interface 1 (keys), off by default; the engine feed, mux and status (slices K2a–K2e, "K2 slices" below; the owner's OK 2026-12-11 14:19) | ▶ current |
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
- **The owner:** template "Omega 12. Keys only through GDHub" (planned as "Omega 15"; its steps are in "K2 slices", D5).
- **Size:** about 4 days (K2 slices).

### K2 slices (planned 2026-12-11, after K1)

What K1 changed for K2: the claim works (Q1, Q4, Q5, Q7), but while it held interface 5 the engine's pad stopped (Q19), the keys process used about 10 % of one core (Q13), an arm outlives the app that made it, and Mac sleep was never tried (Q6, Q17). The slices assume the recommendations under "Decisions for the owner" below; a different answer changes the slice named there.

**Today's cost, for comparison** (a `ps` sample only, 2026-12-11 12:50–12:51, controller on and linked, keys driver not armed; whether the controller was in use is not known): Apple's HID driver process 14.7 % of one core (it serves every HID device, the Omega's interfaces 0 and 1 among them), GDHub's engine 16.6 %, GDHub's main driver process 2.9 %, the keys process 0. K1's hold: 143.7 s of CPU in 24 min 13 s at about 1,850 reads a second, so about 53 µs per read.

**K2a. The keys core and protocol 2** (no install)
- Delivers: plain-C `GDHubKeysCore`:
  - the gate: this interface is in the arm's list, the arm's lease has not run out, the receiver's `bcdDevice` and descriptor length are the armed ones, not terminating, not a decline build;
  - the touch dedupe (the description's significant bytes as a mask);
  - push packing, the snapshot (the last pushed report per ID), and the read-error rule (D4).
- Protocol 2 (`GDHubKeysProtocol.h` and its Swift mirror):
  - `arm` takes the interfaces, a lease (10 s) and the verified `bcdDevice` + descriptor length; new `registerFeed` (async), `setMasks`, `snapshot`, `kick` (restart the reads; reads only);
  - a push is 8 words: interface, report ID and length; sequence; USB arrival time; nonce; 32 payload bytes;
  - status 2 keeps counts, errors and events; no histograms.
- Files: `Dext/GDHubVirtualHID/Core/GDHubKeysCore.{h,c}` (new; the dext target and SwiftPM's `GDHubDextCore` already take the whole `Core/` folder), `Core/GDHubDextCore.h`, `GDHubKeysProtocol.h`, `Sources/GDHub/Output/VirtualHID/KeysProbeProtocol.swift`.
- Tests: the gate's truth table (lease run out, interface not listed, other firmware, decline build); dedupe; push words against the Swift parser (golden); snapshot and gap replay; the error rule's table; `KeysProbeProtocolTests` at version 2 on both sides.
- Implementer: sonnet/high. Install: none. The owner: nothing.

**K2b. The driver passes the keys on** (dext; installed in K2e)
- Delivers:
  - `GDHubReceiverKeys` uses the core. Per read only: a count per report ID, the dedupe compare, then the snapshot copy and the push for a report that matters, and the resubmit. Gap timing, histograms, length ranges, the copy of every packet and the per-read seqlock leave the read path (D2);
  - interface 5 declines unless the arm lists it. Only the measuring row, "Omega 11. Driver probe: who gets the receiver's keys", lists it, and there it still only counts (D1);
  - the feed's completion is set and cleared on each interface's own queue, so the read path takes no lock; no feed registered means the snapshot still updates and nothing is pushed;
  - reads restart at power-on and on `kick` (D3, D4);
  - the firmware check reads the host's cached device and configuration descriptors (no bus traffic).
- Files: `GDHubReceiverKeys.{cpp,iig}`, `GDHubKeysUserClient.cpp`, `GDHubKeysState.cpp`, `GDHubKeys.h`.
- Tests (`ReceiverKeysSourceTests`, extended):
  - still nothing sent: IN pipe only, no `DeviceRequest`, `ClearStall` or OUT pipe;
  - nothing allocated, locked or logged on the read path, push included; the feed touched only on the interface's queue;
  - `kick` and power-on only resubmit reads; no `getrusage`, `clock_gettime` or `proc_` call;
  - the personalities exactly the five, the entitlement unchanged;
  - `scripts/build-xcode.sh --check` passes, with and without `--keys-decline`.
- Implementer: sonnet/high. Install: the driver (the next build, 28 unless another comes first), together with K2c–K2d's app in one install (K2e). The owner: nothing yet.

**K2c. The engine reads the keys from the driver** (Swift; off by default)
- Delivers:
  - `KeyboardReportDecoding`: the descriptor guard and decode moved out of `KeyListReader`, behaviour unchanged;
  - `ReceiverKeysClient`: one lasting connection (hello, `registerFeed` on the engine's queue, masks from the description's touch layout); `arm` for interface 1, renewed every 2 s while `omegaKeysPath = driver`; the snapshot on a sequence gap or a new nonce; `kick` after a wake;
  - `DriverKeyboardFeed` with `exclusive` true, so O7l and O7m behave as tested (no key silence, GDHub types every key), and `KeyboardSourceMux`;
  - the firmware memory: a `bcdDevice` seen in shared mode with the pinned descriptor, kept in the engine's state folder;
  - `omegaKeysPath` (shared by default); sleep: every key let go before, the flow checked 3 s after wake (D3);
  - `EngineDeviceStatus.keysSource` with its reason; the push delay (now minus USB arrival) in the engine's meter, for the latency Plan K promised to measure.
- Files: `Sources/GDHub/Engine/Omega/KeyListReader.swift`, new `KeyboardReportDecoding.swift`, `DriverKeyboardFeed.swift` and `KeyboardSourceMux.swift`, `OmegaPadParts.swift`; new `Sources/GDHub/Output/VirtualHID/ReceiverKeysClient.swift` (`KeysProbeClient` stays for the command line and the measuring row); `EngineService.swift`; `EngineControllerStatus.swift`.
- Tests:
  - `OmegaExclusiveTests` through the feed; the mux;
  - the arm policy: shared never arms; driver arms interface 1 only, never 5; the renew cadence; renewing stops on shared;
  - the descriptor SHA and the firmware gate; an old driver (protocol 1) means shared, unchanged;
  - a gap or a new nonce replays the snapshot and lets go of a stuck key;
  - the K1 run's report 1 (17 bytes) and report 2 (15 bytes) decode the same through both sources;
  - `EngineIsolationTests` unchanged.
- Implementer: sonnet/medium. Install: none on its own. The owner: nothing.

**K2d. The switch, the status texts and the template** (Swift, app; after the mockup is approved)
- Delivers:
  - Driver menu (Developer only): "Omega keys read by ▸ Shared, as before / GDHub's driver";
  - the status texts of `docs/mockups/k2-keys-status.html` (D6), once approved, on the Omega's page and in the Driver menu;
  - the measuring row's arm becomes a lease the app renews while the row runs;
  - the template "Omega 12. Keys only through GDHub" (D5) and its engine ops (`keysPath`, `keysPathStatus`).
- Files: `Sources/GDHub/UI/DriverCommands.swift`, `UI/ListedDeviceScreen.swift`, `Devices/ListedDevice.swift`, `Developer/DevOmegaTemplates.swift`, `Developer/DevKeysProbe.swift`, `Developer/DevEngineOps.swift`, `App.swift` (the status feed).
- Tests:
  - `OmegaTemplatesTests`: row 12 with its exact title;
  - the new row: no listen step between the two off/ons (as K1d's test); back to shared on Stop, on Back past the switch and when the app closes; every ask lists every outcome plus "Something else" and "Not sure";
  - the status texts equal the mockup's.
- Implementer: sonnet/medium; the test runs haiku/low. Install: none on its own. The owner: approves (or marks up) the mockup first.

**K2e. Install and the owner's run**
- Delivers:
  - before the install, an independent read of the driver diff (as before build 26);
  - the install by the takeover plan's U1–U7, asked first and never while you may be testing: data backup; both driver processes ended; approval only if macOS asks; 30 s crash watch; "1. Full check" on the Envision;
  - your run of "Omega 12. Keys only through GDHub";
  - CPU in the four phases (D2); the results written here as "K2 results".
- **The steps that differ for build 28 over build 27** (the pre-install review, finding 1: build 27's driver answers protocol 1, and a protocol-2 app cannot talk to it, so its keys process would survive U4 and keep the `.keys` match category):
  - after U2 (app quit) and before U3 (build): end the old keys driver with the **installed** build-27 app's own command line, `/Applications/GDHub.app/Contents/MacOS/GDHub --keys-probe terminate` (that app speaks protocol 1, so its hello is accepted);
  - after U5: check that exactly one keys process runs and that it is new (`ps -axo pid,lstart,comm | grep -i virtualhid`, compared with the pids from before), and that `--keys-probe status` from the new app answers build 28; if the old keys process is still there, the fallback is a Mac restart (asked first);
  - from build 28 on the normal U4 (`--dev-terminate-driver`) ends both driver processes whatever protocol they speak (terminate is sent after any hello, and the driver lets an authorized caller terminate whatever protocol it asked for).
- Models: the review opus/xhigh (read-only); the install sonnet/medium; the `ps` samples and log reads haiku/low.
- The owner: "Install now" when free; about 25 minutes for the row (a little more with the optional sleep step).
- Rollback: unchanged (see "Rollback").

**K2 installed (2026-12-11 17:12 "Install now"; 17:15, driver build 28 with the app).** By U1–U7 with the steps for 28 over 27:
- data folder copied to the rollback folder first; the owner's layout, mapping, profiles and window files equal to the copy afterwards;
- after U2 the installed build-27 app's `--keys-probe terminate` ended the old keys process (pid 701, protocol 1); U4 then replaced the driver, `activated enabled` after 5 s with no approval asked; two new driver processes, no old one left; the new keys process answers protocol 2, not armed, interface 5 declined (not armed), interface 1 not offered (Apple's driver keeps it until the next link);
- dext log lines are live-only, so U5's "root start build 28" log check finds nothing afterwards; the build is read from `systemextensionsctl` and the engine's `connected(dextBuild: 28)` instead;
- engine: one run, steady for 30 s, no new crash report; the Omega drives the pad (`keys-source=shared`); the receiver's firmware memory was written at once (bcdDevice 0x0402, descriptor 356 bytes, the pinned SHA); one GDHub.app.

**K2a + K2b built together (2026-12-11, not installed).** Protocol 2 changes both sides of the driver, so one implementer did both and they are one commit; `swift test` 3,964 tests green, `scripts/build-xcode.sh --check` passed plain and with `--keys-decline`. The protocol header moved to `Core/GDHubKeysProtocol.h` (the core needs its numbers). The measuring row arms with a 10 s lease and does not renew it until K2d. Open until K2e: whether DriverKit accepts a repeated `AsyncCompletion` on one completion (nothing in the driver called it before).

**K2c built (2026-12-11, app side, not installed).** The engine reads the keys from the driver when the defaults key `omegaKeysPath` is `driver` (shared by default, so nothing changes until the switch). It arms interface 1 only, renews the 10 s lease every 2 s, remembers the receiver's firmware (`devices/omega/state/receiver-firmware.json`) from a shared read under the pinned descriptor and arms only with it, replays the snapshot on a gap, and lets go of every key before sleep. Switching back to shared disarms at once but keeps the feed until the driver lets go at the next off/on, so the keys never go dead in between. `swift test` 4,036 green; nothing yet against the real driver.

**A correction to K1's Q6:** the app's table of error names was wrong (it called 0x2D8 "aborted" and 0x2ED "not ready"). K1's switch-off reads ended with 0xE00002ED (*not responding*) and 0xE00002EB (*aborted*), one each per interface. Both are in the core's "cut" list, so the D4 rule is unchanged.

**Size:** about 4 days: K2a 0.5–0.75, K2b 1, K2c 1–1.25, K2d 0.75, K2e 0.5; plus your 25 minutes.

#### Decisions for the owner

**D1. Interface 5 (the game pad's channel) in K2**
- (a) K2 takes only interface 1: the paddles, side buttons, G-keys and touchpad. Interface 5 stays with GDHub's engine exactly as today, and moves into the driver in Plan L's L3, where the mapping needs it.
- (b) K2 takes both and passes interface 5's pad messages on to the engine too (K2b passes them, K2c adds a pad source beside `XInputInterfaceReader`, the row adds pad questions; about a day more).
- **Recommended: (a).** Nothing but GDHub reads interface 5, so holding it stops no stray key. It would only put the pad, the part you use most, on a new path, double the driver's CPU and add a day, and L3 rebuilds that part anyway in its one driver update. So (a) reaches "mapping in the driver" sooner. The arm takes a list of interfaces, so L3 adds 5 without a protocol change. If you choose (a), Plan L's K2 row and L3 get one line each.

**D2. CPU**
- Target: the keys process at most **4 % of one core** while it holds the keys (K1: about 10 % holding both interfaces). Also, Apple's HID driver, GDHub's engine and both GDHub driver processes together are no busier in driver mode than in shared mode.
- What leaves each read: the timing statistics and histograms, the copy of every packet, the length ranges, and the per-read seqlock (a counter pair that lets the status read safely). What stays: counts, errors, and the snapshot copy when a report is passed on.
- What reaches the engine: one message per report that matters. Keys and consumer reports always; touch only when a finger, a position or the click changed, never the scan counter, so nothing at rest.
  - No batching timer: it would add delay.
  - Every report carries the whole state (the keys down, the fingers), so a lost message is repaired from the snapshot.
  - Under a moving finger the engine gets up to about 850 messages a second, about what its HID callback gets today for every touch report.
- How it is measured: from the shell only, never inside the driver (DriverKit's sandbox kills a driver that reads its own CPU time).
  - `ps -o %cpu,time -p <pid>` twice, 60 s apart, for the keys process, the main driver process, the engine and Apple's HID driver process;
  - four phases: shared with the controller on; shared with it off; held, hands off; held, touchpad in use.
- **Recommended:** take the 4 % target. If DriverKit's own cost per read keeps it above 4 % (850 reads a second come with or without a finger), the bar becomes "no more than Apple's own driver spent on the same interface" (controller on minus off), and K2e records that.

**D3. A forgotten arm, and Mac sleep**
- The arm:
  - (a) the engine clears any arm when it starts. Misses an app that quits mid-row while the engine keeps running.
  - (b) the arm lasts only while the engine's connection is open. The measuring row would then have to go through the engine.
  - (c) every arm is a 10-second lease that whoever made it renews every 2 s (the engine while the switch says driver; the app while the measuring row runs). The driver checks it only when the controller links, so it needs no timer.
- Sleep:
  - before sleep the engine lets go of every key, as the pad does;
  - the driver keeps its reads across the sleep: a read cut off by something other than its own stop is read again at wake;
  - 3 s after wake the engine checks that reports flow (touch reports arrive about 850 a second even at rest). If not, it asks the driver once to restart its reads, then shows "Keys: stalled — switch the controller off and on".
- **Recommended: (c)** plus the sleep handling. An arm then never outlives whoever made it by more than 10 s, crash or quit included. A hold already in place stays until an off/on, as you chose ("Keep last mapping": the keys pause until GDHub's engine is back). The row's optional sleep step tests it; K1 never did.

**D4. Read errors**
- (a) Three kinds:
  - At a switch-off each read in flight ends once with an error (K1: one "not ready" and one "aborted" per interface, one per read). That is the normal end of a link: counted apart, never shown as a fault, not retried.
  - A read cut off by something other than the driver's own stop (a Mac sleep): read again at wake, or when the engine asks.
  - Any other error: retried up to 8 times in a row, then the reads stop and the status asks for an off/on. The driver never clears a stall itself: that would send a request to the controller.
- (b) Any error ends the reads until the next link. Simpler, but a Mac sleep could leave the keys dead until an off/on.
- **Recommended: (a).**

**D5. The template: "Omega 12. Keys only through GDHub"**
- The plans called it "Omega 15". In the picker it is the Omega's 12th row, after "11. Driver probe: who gets the receiver's keys"; K3's "Omega 16" and K4's "Omega 17" get their picker numbers the same way when they are built.
- Steps:
  1. consent; the controller on;
  2. GDHub switches the keys to its driver; off/on;
  3. what the keys line says;
  4. side buttons, paddles and G-keys: does each do its GDHub mapping, once?
  5. G2 and G4: does the volume change as GDHub maps it? (twice per press would mean a leak);
  6. a paddle shifter, then a TrackPad Shifter, each with a face button;
  7. the touchpad as you use it;
  8. hold a paddle 3 s and let go: nothing stuck;
  9. GeForce NOW in a stream: only GDHub's mapping, no extra key;
  10. optional: Mac sleep and wake, then a paddle and a G-key;
  11. back to shared on entry, off/on; the mapping back; as it was.
- Between the two off/ons there is no listen step (K1d: the app's own listener gets nothing while the driver holds). Every step there is a question that lists every outcome, "Something else" and "Not sure", and records the engine's count of keys from the driver. No TextEdit question (the G-keys send F13–F23 now); no SteelSeries question.
- **Recommended:** this row. Lighting the drawing from the engine's mirror during the hold is possible later (K3), if you want to see the presses.

**D6. Status texts**
- They need a mockup first: `docs/mockups/k2-keys-status.html`. It shows each situation where you would see it: the Omega's page status line and the Driver menu.
- In K2 they show only with GDHub ▸ Developer on. In K3 (on by default) only the three that need your hands show without Developer, and without the word "driver": the keys wait for the next connect, the keys stalled, and the engine away. Each asks you to switch the controller off and on.
- **Recommended:** approve the mockup, or mark it up, before K2d.

**The owner's answer (2026-12-11 14:19): "Go as recommended".** So D1 (a): K2 takes interface 1 only; D2: the 4 % target, with the fallback bar; D3 (c): the 10-second lease, plus the sleep handling; D4 (a); D5: the row "Omega 12. Keys only through GDHub"; D6: the mockup's texts as drawn. K2a starts now.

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
