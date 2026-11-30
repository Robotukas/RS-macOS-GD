# The engine owns the controller connection (engine-agent plan E2b)

Status: **plan v1 (2026-11-29), reviewed as part of app-profiles plan v3, approved 2026-11-30 ("Apprall").** On 2026-11-29 the owner decided
that the background engine, not the GDHub window, holds the controller for app profiles: "In the background engine"
(`docs/plans/app-profiles-plan.md`, "Answers"). Plan v3 of app profiles put the move in its phases P2–P4. An independent
read-only review of v3 against the code (16 findings, "Review" below) advised making the move its own plan, with its own
ledger. This is that plan. App profiles depends on it: its hold starts only after C4.

What does not change for the owner: every feature that exists today (battery, the profile colour, the sleep presets,
"Give the controller back its own settings", Developer mode rows 1–18) works the same after the move. Nothing new is
written to the controller by this plan.

## Phases

| # | Phase | Title | Exit | Status |
|---|---|---|---|---|
| 1 | C0 | Plan, review, the owner's OK | Review folded in; the owner's OK quoted | ✅ done 2026-11-30 00:37 (the owner: "Apprall", for this plan with app profiles v4) |
| 2 | C1 | The control channel on its own actor, still in the app (app-only install) | `ControlActor` runs the control channel and the guard; the UI reads a main-actor mirror; Developer mode's lease calls are async; all their tests pass on the actor; rows 13 and 16 pass on the owner's controller | ✅ done 2026-11-30 18:27: installed app-only 18:11 with C2 from main (a9fb22e, then 0de95f5 with typed answers), driver 24, layout and mapping equal to their copies; row 13 passed 18:15 (mode 1, the key table read and accepted, the same bytes as H1) and row 16 passed 18:26 (own mode steps the profile, software mode does not, Profile handed over arrives only as software events, given back with the colour back), on the actor |
| 3 | C2 | The link (E2b) and an engine that can open interface 4, sending nothing (app-only install) | XPC with the rules below; hello with the engine's instance id; leases and "editing" bound to the connection; the engine's controller status file; the engine opens interface 4 and receives (no send); tests green | ✅ done 2026-11-30 18:28. The first install (18:04) crashed the engine at launch in a loop (22 reports, about 30 s; "Device has already been activated/cancelled": the interface 4 reader registered its callback on the manager's already scheduled device reference); the last good build was back at 18:07; fixed (the reader opens and schedules its own reference; checked first with a standalone receive-only program) and installed 18:11. Live: the engine runs once with no crash; the link up with the app connected (the peer requirement accepts the installed app); interface 4 opened (success) with no Input Monitoring prompt; during row 16 the engine's reader got the replies (54) and the 4 software events of software mode; sends nothing |
| 4 | C3 | The move: the engine talks to the controller; the app only reads (app-only install) | Battery, slot, sleep timer, give-back and Developer mode's controller ops through the engine; SIGTERM restore within its budget; rows 13, 16, 17, 18 pass again; in engine mode the app has no sender | ▶ installed app-only 2026-11-30 18:4x from the branch merged with main (ad0eb14, now main), driver 24, layout and mapping equal to `c3-1130-1834`; `build-xcode.sh --check` passed; 1934 Swift + 189 Python tests. Live: no crash in 30 s, the engine runs once and holds the control channel; it read the battery (28 %), the profile slot (2) and the sleep setting (60 min) itself; the hold is off (its setting off by default) and nothing is changed; input live on the driver. ✅ done 2026-11-30 18:45 except one live check: rows 13 (18:36), 16 (18:37), 17 (18:38) and 18 (18:41, after a first try at 18:39 stopped while the step waited for Profile and saw only the Xbox button) passed through the engine, the controller given back each time with nothing left changed. Still to see live: the SIGTERM restore within its budget, at the first install while the hold or a run has the controller (P3) |
| 5 | C4 | Results, docs, HANDOFF | Engine-agent plan §2, §3.4 and E2 updated; committed and pushed | planned |

App-only installs (`scripts/build-xcode.sh --no-open --release --same-build`, which also reinstalls the engine agent, then
`open /Applications/GDHub.app`); driver build 24, `Dext/`, `Shared/` and project.yml's driver block untouched. Before every
install: copy the layout and mapping files to `~/GDHub-rollback/`, compare after the relaunch.

## Where things run

| | Today | After C3 |
|---|---|---|
| Interface 4 output (Bragi requests) | the app (`App.swift:71–77`, `HIDMonitor.swift:122`) | the engine only |
| Interface 4 input | the app: Bragi replies (0x01) to the control, the rest to `EnvisionProDevice.handle` (`App.swift:62–68`) | the engine: replies, software events; the app: software events (0x03) and report 0x11 for Developer recordings, and it **drops 0x01** in engine mode (otherwise every keep-alive reply lands in `logRaw` and the input monitor, `EnvisionProDevice.swift:313–315`) |
| `EnvisionProControl`, `ControllerTakeover`, `ControllerLease`, `ControllerInflight` | the app, `@MainActor` | the engine, on `ControlActor` |
| Battery, slot, sleep timer reads and writes | the app | the engine; the app shows them from the engine's status file and asks for a sleep change over the link |
| Restore triggers | the app: power cycle, sleep/wake (`NSWorkspace`), launch, the Cmd-Q gate, the menu | the engine: power cycle, sleep/wake (`PowerObserver`), launch, SIGTERM, the menu over the link |
| Developer mode's lease and ops | in process (`DevSession.swift:318–335, 543–548, 610–646`) | over the link; the recordings stay in the app |
| In-app mode (no engine, `App.swift:114`); the E1 fall-back to it (`App.swift:116`) | the app | the app, as today, built at run time; it keeps the Cmd-Q gate |
| Display-only copy (`App.swift:39`) | reads | reads the engine's status file; never sends |

## C1: the control channel on its own actor (in the app)

A concurrency change, not a queue swap. The control channel runs on `Task` chains, `CheckedContinuation` and `@MainActor`
closures (`EnvisionProControl.swift:188–199, 237–244, 384–399, 465`), and `ControllerLease` is `@MainActor`.

- **`ControlActor`**: a global actor whose executor is a `DispatchSerialQueue`. It keeps async/await, passes the engine's
  isolation scan, and is not `vhidQueue` (`SetReport` blocks) or the engine's existing `controlQueue`, whose name the
  SIGTERM handler uses (`EngineService.swift:13, 181`).
- **The UI** reads a main-actor mirror `ObservableObject` (battery, slot, sleep setting, busy, changed), fed from the
  actor. The engine-side types hold no `@Published` and are not `ObservableObject`s.
- **Timers** move from `RunLoop.main` to the actor's `ControlScheduler`; the tests' `FakeControlClock` drives it.
- **Synchronous callers become async in this phase:**
  - `DevSession.start` (`beginRefusal`, `begin`, `DevSession.swift:318–327`): a "Starting…" state, and a guard against a
    second start.
  - The `.grantConsent` and `.setPowerCycleSuspended` actions (`:543–548`), with their order kept: consent, then the next
    step's ops (`DevRunCore.swift:2040–2041`).
  - The Cmd-Q gate's `needsRestoreBeforeQuit` (`ControllerTakeover.swift:771–774`).
  - `ControllerCommands` bindings.
- **Interface 4 has one reader in the app** in this phase: `HIDMonitor`'s 0x01 routing moves to the new
  `InterfaceFourReader` (`IOHIDManagerSetDispatchQueue`, as `GamepadHIDReader`). Two readers in one process would
  deliver every reply twice.
- **Tests:** the takeover, lights and Developer controller tests (about 1,700 lines) drain with `Task.yield()` on the
  main actor today (`LightsReadingTests.swift:27–28`); they get a pump for the actor's executor.
- **The isolation scan** (`EngineIsolationTests.swift`) learns the new engine-side files: `EnvisionProControl`,
  `ControllerTakeover`, `ControllerInflight`, `HardwareDescription`, `LightsDescription`, the process-liveness helpers now
  in `DevInputPathControl` (Foundation and Darwin only; moved to a shared file), `InterfaceFourReader`, and the IPC files.
  Engine-agent plan §3.4's rule names `EnvisionProControl` and `HIDMonitor` as forbidden: C4 updates it (`HIDMonitor` stays
  out).

## C2: the link (E2b) and the engine on interface 4, receiving only

The engine-agent plan's E2 design is the base (§5: `NSXPCConnection` to `com.interlinked.gdhub.engine`, two `@objc`
methods carrying JSON, a code-signing peer requirement). E2's 2 s timeout and its rule that commands run on `vhidQueue`
(§5.3–5.4) do not fit controller commands: ops may take up to 60 s and a restore 10 s (`DevRunCore.swift:427–429`), and
a single handle command may wait 2 s (`EnvisionProControl.swift:225`). So E2b sets these rules:

- **Deadlines per command:** reads 3 s; a controller op answers "accepted" at once and sends its result later as an event,
  with the run's deadlines. Controller commands run on `ControlActor`.
- **One ordered connection per app copy**, and the order is the order sent (consent before the next step's ops).
- **Bound to the connection:**
  - A Developer lease and the "editing" flag (used by app profiles) belong to the connection that made them. When it is
    invalidated (the app quits or crashes), the lease ends with a restore and the flag clears.
  - "Editing" is sent as a level and sent again on reconnect.
- **Hello** carries the engine's instance id (pid + process start time). A changed id mid-run means the engine
  restarted: the run gets `restoredEarly(engineRestarted)`.
- **Who may change the controller:** commands that change it are accepted only from a peer whose executable is
  `/Applications/GDHub.app/Contents/MacOS/GDHub`. A display-only copy built by `bundle.sh` passes the signing requirement
  but gets reads only.
- **Status** goes in a file, as the tap status does: `state/engine-controller-status.json` (battery, slot, sleep setting,
  changed or not, the lease owner), written atomically on change and every 30 s, read by a kqueue watch.
- **Developer events carry absolute times:** op starts and slot readings in `CLOCK_UPTIME_RAW` ns
  (`LatencyMeter.swift:109`, system-wide). An op's `tMs` today counts from the lease's start (`ControllerTakeover.swift:316`),
  which after a hold's give-back may be seconds before the run's t0.
- **Developer mode's other controller inputs** move to events: the slot readings that feed `profileSlotTap` and
  `profileAtStart` (`App.swift:82`, `DevSession.swift:357`). The trigger that reads the slot after a Profile release
  (`App.swift:80`, `EnvisionProDevice.swift:347–348`) moves to the engine; it sees Profile in report 0x06 itself.
- **The engine opens interface 4** for input in this phase and checks that it can open it for output (its Consumer
  collection may need Input Monitoring for this process): it opens, sends nothing, and logs what it was allowed.

## C3: the move

- The engine creates `ControlActor`'s control channel and guard on interface 4; the app (engine mode) builds none.
- **"Only the engine sends" is enforced:**
  - In engine mode the app has no sender object at all.
  - The engine writes the in-flight file whenever it holds the channel, so older builds and display-only copies, which
    send reads only when no in-flight file exists (`ControllerTakeover.swift:237–242`), stay quiet.
  - A hand-run `bragi.swift` is the owner's own act and is documented as such.
- **The in-flight file** stays at `dev-runs/.controller-inflight`, the only path (older builds look there), written by
  the engine with its pid and start time.
- **SIGTERM** (bootout on every install, logout, `launchctl kickstart -k`):
  - The handler restores first, with a budget of about 4 s, then clears the volume keys, then tears down the pad.
  - `ExitTimeOut` becomes 10 s and is pinned in `EngineAgentTests`; it is not pinned today.
  - The bootout waits in `scripts/engine-agent.sh` (`bootout_wait`, `kill -9` after 6 s) and `EngineAgent.bootoutAndWait`
    (`EngineAgent.swift:162`) become `ExitTimeOut` + 1.
  - A restore that does not finish is covered by the next launch's restore from the in-flight file.
- **Mac sleep:** `PowerObserver` waits only 1 s for the pad (`PowerObserver.swift:61–70`). The controller restore gets its
  own budget of 2 s, best effort; the wake sets the controller right if sleep could not.
- **Fast user switching:** each user's engine runs (`LimitLoadToSessionType` Aqua) with its own in-flight file, so neither
  sees the other. Only the engine whose user is the console user (SystemConfiguration's `State:/Users/ConsoleUser`; not
  `NSWorkspace`, not CGSession) sends to the controller. An engine switched out stops sending; one switched in waits 5 s
  before its first request.
- **The Cmd-Q gate** goes in engine mode (the engine holds); in-app mode keeps it.
- **Regression:** rows 13 (read only), 16, 17 and 18 on the owner's controller, through the engine.

## Safety rules

1. Never two senders: before C3 only the app sends, from C3 only the engine (in engine mode).
2. Nothing new is written to the controller by this plan; every write that exists today keeps its restore.
3. The engine's isolation rules stay (no `@MainActor`, AppKit, SwiftUI, `NSWorkspace`, `beginActivity`); the scan grows
   with the new files.
4. Before every install, the layout and mapping files are copied and compared after the relaunch.
5. No driver change, no `Dext/` or `Shared/` edit; no disassembly; no sudo.
6. Every hands-on check is a saved Developer-mode template (rows 13, 16–18 here), run from the picker.

## Risks

- **C1 is the largest step.** The tests' pump and the async lease calls touch Developer mode's run core. Mitigation: C1
  ends with rows 13 and 16 on the owner's controller before anything moves.
- **Every install is now a give-back** (the engine restores on bootout): today it changes nothing because nothing is held;
  with app profiles' hold it will bring the rainbow and the swallowed first Profile press.
- **The RSUGD rename** (planned) changes the agent's label, the Mach service, the peer requirement and the data paths. The
  link takes these names from `GDHubID` constants, so the rename changes one place; it is not part of this plan.

## Review

The move's part of the review of app-profiles plan v3 (2026-11-29, independent, read-only, against the code), as folded
in here:

| # | Severity | Finding | Where it went |
|---|---|---|---|
| 3 | major | C1 is a concurrency rewrite: Task chains, continuations, `@MainActor` closures; tests drain on main; synchronous callers; two interface-4 readers deliver replies twice | C1 |
| 4 | major | E2's 2 s timeout and `vhidQueue` rule do not fit controller commands; order is load-bearing | C2: deadlines, accepted-then-event, one ordered connection |
| 5 | major | Leases not tied to a process or connection; engine respawn mid-run | C2: bound to the connection, hello's instance id, `engineRestarted` |
| 6 | major | Bootout kills after 6 s whatever `ExitTimeOut` says; `ExitTimeOut` not pinned; `controlQueue` name clash | C1 (`ControlActor`); C3 (SIGTERM order and budgets, waits raised, pinned) |
| 8 | major | Fast user switching: two engines, two in-flight files | C3: the console user's engine only |
| 10 | major | Developer inputs that move: slot readings, the after-release read, `tMs` origin; software events both read and sent | C2: absolute times, events; the app keeps reading 0x03 and 0x11 |
| 11 | major (scope) | The move should be its own plan; it rewrites E2 and §3.4 | This plan; C4 updates the engine-agent plan |
| 13 | minor | The isolation scan's list | C1 |
| 14 | minor | Enforcing one sender; older builds and display-only copies; in-app mode; drop 0x01 in the app | "Where things run"; C3 |
| 15 | minor | Interface 4 may need Input Monitoring; "the engine's answers beside today's values" must not mean the engine sends before C3 | C2: open and receive only, check output permission |
| 16 | minor | Two in-flight paths with no rule; the rename's timing | C3: one path; Risks |

Findings 1, 2, 7, 9 and 12 concern the hold and the profiles and are in `docs/plans/app-profiles-plan.md`.
