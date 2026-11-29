# App profiles per game: the app holds the controller and switches its own profiles

Status: **plan v2 (2026-11-29), reviewed, not approved.** v1 was made from the controller tests' answers (U1–U6,
`docs/research/controller-hardware-vs-app.md`, "Questions for this controller") and a read-only map of the code. It had an
independent read-only review against the code: 16 findings (1 blocker, 9 major, 6 minor), spot-checked and folded in
below; "Review (v1 → v2)" at the end says where each went. Next: the owner's answers to "Questions for the owner", the
mockup's approval, then P1. Mockup: `docs/mockups/app-profiles.html` (v1; approved before any UI code).

The owner chose this feature on 2026-11-29 ("App profiles per game", after the K6 summary) and answered three questions:

| Question | The owner's answer |
|---|---|
| How GDHub knows which game is played (a Steam game runs as its own Mac app; GeForce NOW and Shadow PC stream it, so the Mac sees only "GeForce NOW" or "Shadow") | **"Front app + Profile"**: the profile follows the app in front; inside an app with several profiles, Profile switches between them |
| What a Profile press does once GDHub owns it | **"Both"**: a short press steps to the next profile of the app in front; Profile + G1…G5 jumps to profile 1…5 |
| What one profile holds | **"Button mapping, Bar colour, G2–G4 volume keys"** |

The owner's earlier words that set the direction: "use the G1-G5 profile, stating which profile from the app to use, and
ignore the profile on the controller itself, which can be set per game in the app"; "Hardware has defaults and limits,
while the app has no limits."

## Phases

The work is in two halves with a stop between them: **the hold** (P1–P3: GDHub keeps the controller in software mode
with the bar in one colour, and the owner plays with it for a few days) and **the profiles** (P4–P8). The second half
starts only after the owner says the hold is good to live with.

| # | Phase | Title | Exit | Status |
|---|---|---|---|---|
| 1 | P0 | Plan, review, mockup, the owner's OK | Review folded in (v2); the owner's answers quoted in "Answers"; mockup approved | ▶ current |
| 2 | P1 | Hardware checks the hold leans on (rows 19, 20); Back fixed in Developer mode (app-only install) | Every control's report and event bit in software mode with the hold's table; the 0 bytes decided; the light's rewrite rule; the rainbow after a give-back; the hardware description corrected | planned |
| 3 | P2 | The hold: the long-lived lease, the setting, the bar colour, the engine's software-mode rules (app-only install) | Tests green with the fake controller and a delayed clock; installed; layout and mapping equal to their copies | planned |
| 4 | P3 | The owner lives with the hold (row 21, then a few days of play) | Row 21 passes; the owner's word that games, paddles, G keys, volume and the bar are right with the hold on | planned |
| 5 | P4 | Profiles model, store and migration (no UI, nothing sent to the controller) | Tests green; "Default" holds the owner's outputs unchanged; backups and the state file | planned |
| 6 | P5 | Switching: Profile, Profile + G1…G5, the app in front; the engine's "Profile held" rule | Tests green; one writer of the mapping; no G-key output and no volume change during a combo | planned |
| 7 | P6 | UI: the profile chip, Profiles mode, the Controller menu (app-only install) | Built from the approved mockup; installed; layout, mapping and profiles equal to their copies | planned |
| 8 | P7 | Owner runs rows 22–24 | Every step passes; the owner's profiles and mapping left as they were | planned |
| 9 | P8 | Results, docs, HANDOFF | Committed and pushed | planned |

App-only installs throughout (`scripts/build-xcode.sh --no-open --release --same-build`, then
`open /Applications/GDHub.app`); driver build 24, `Dext/`, `Shared/` and project.yml's driver block untouched. Before every
install: copy `envision-pro-layout.json`, `envision-pro-mapping.json` and (from P4) `envision-pro-profiles.json` to
`~/GDHub-rollback/`, compare after the relaunch. Tests never touch the real data folder.

## What the tests already settled (and what they mean here)

- **Software mode is the price of everything here.** The light can be set only in software mode (U2); in software mode
  Profile does not step the onboard profile (U3/U4), so the controller stays on one onboard profile and the app's profile
  is the only one that changes.
- **Software mode must be held:** about 60 s without host traffic and the controller is its own again (U3); the
  keep-alive (`12` to targets 8 and 9 every 10 s) holds it. Switching off and on undoes it all (U6). Report 0x06 byte 15
  bit 0x02 shows the mode in every report (H3), so a lapse can be seen without asking.
- **The light goes off about 16 s after software mode begins** (U2). Whether a write restarts that time is not known
  (P1, row 19).
- **The key table counts only in software mode** (U5). The owner's table has G1–G5 at 0, which in software mode removes
  them from report 0x06 and silences G2–G4's media keys; bytes 0, 15, 24 and 25 are 0 too. Profile is 1, the owner's
  value: in software mode it shows in report 0x06 (button 17, byte 14 0x01) and as software event bit 31, and does not
  step the onboard profile (H4, H5's second pass).
- **Software events** (`03 01 02 <mask>`) come in software mode for keys at 0 and at 1 (H3, H5); bit n is key-table
  position n (H4). Seen so far only for A, paddle outer right, G2–G4, Profile and one other control (bit 16, H6).
- **Software mode removes the paddles' echo** (H3, measured on paddle outer right): a paddle then sends only its own bit.
  A paddle left on "Controller's profile" (`.builtIn`) reaches the pad only through that echo
  (`PassthroughPadMapper.swift:10–13`), so it would be dead in a game. SAX losing its A/B echo is inferred (row 20).

## Design

### Who holds the controller: the GDHub app, not the engine

The background engine (`GDHub --engine`, LaunchAgent) owns the virtual pad from login, but has no Bragi control channel
and talks to the app only through files (`Engine/EngineService.swift`; the plist's MachService is unused). The control
channel, `ControllerTakeover` and the software events live in the app (`App.swift:43`; `EnvisionProDevice.handle`,
`EnvisionProDevice.swift:304–310`). **v2 keeps the hold in the app** (question 1 asks the owner): profiles and the bar
colour work while GDHub runs (a closed window does not quit it), and "Open GDHub at login" keeps it running. The engine
follows what the app writes and what it sees in report 0x06 itself.

**Only one copy holds:** the copy in `/Applications`, in engine mode. A display-only copy (`App.swift:39`) and the
in-app GUI mode (`App.swift:114`, no engine) do not offer the hold (hidden, not greyed); every copy reads the in-flight
file, and only the holder acts on Profile presses.

### The hold (P2)

A long-lived lease owned by "profiles" in `ControllerTakeover`.

- **Consent:** a setting, "Let GDHub run the controller" (Controller menu; off at first; stored per copy path, not shared
  with a display-only copy). Turning it on is the owner's OK for the writes below. "Give the controller back its own
  settings" turns it off and restores.
- **Set up** on every controller "on" while the setting is on: launch, retry, power-on, wake, reconnect, a software-mode
  lapse. The reasons today all end a lease ("restored early", `ControllerTakeover.swift:610–630`); for this lease, power
  cycle, launch, retry and wake set up again, while Mac sleep, Cmd-Q, the menu item and the setting turned off end it.
  The steps:
  1. Read the key table. The first accepted reading is the restore copy and is kept across set-ups. A later reading is
     accepted only if it equals the copy. If it differs (another program or a lapse left it changed), the hold stops and
     says so; it never adopts a changed table as the owner's.
  2. Software mode.
  3. Write the hold's table (from P1: G1–G5 at 1, and any other 0 byte P1 shows must be 1), then read it back. If the
     read-back differs, the hold gives the controller back and says so (H4 run 1's open failed once with −2).
  4. Keep-alive on; the bar written in the active colour (LED index 0, U1).
- **Lapses are noticed:** `EnvisionProDevice.ingest` watches report 0x06 byte 15 bit 0x02. When it clears while the hold
  is on and the controller is active, the hold sets up again (at most once per 10 s, and it stops with a note after three
  lapses in a minute).
- **No App Nap:** a `ProcessInfo` activity (`.userInitiatedAllowingIdleSystemSleep, .latencyCritical`, as `PadActivity`)
  is held for as long as the hold is on. In engine mode the app has no other opt-out, and a full-screen Shadow window has
  napped GDHub before (`PadActivity.swift:5–6`), which would delay the keep-alive and the light past their limits.
- **The light:** written again by the rule P1 finds (row 19), and on every colour change. Each write goes through
  `runExclusive` without raising the app's busy flag. The research doc's "never on a timer" rule assumed a stored write;
  colours are not kept by the controller (U6; OpenLinkHub issue #519), so a rewrite is treated as a RAM write [inferred],
  and the risk stays listed.
- **The sleep timer is written inside the hold** (its own write without the closing mode-1 step), so the presets keep
  working while held; today `sleepApplyAllowed` refuses while the controller is changed and `runApply` ends in mode 1.
- **The onboard slot:** while held, the 60 s and after-Profile reads of property 0x6E stop (`refreshProfileSoon`); the
  Controller menu and the picture show the app's colour, not the slot.
- **Give back:** the converging restore as today (mode 1, the table as read). If P1 shows that keeping the lights handle
  open avoids the moving rainbow, the give-back does that; otherwise its note says "press Profile until the colour is
  back" (the first press is often swallowed, H4/H6). A crash leaves software mode on for about 60 s (U3); the next launch
  restores as today.
- **Developer runs:** `begin` refuses while any lease exists (`ControllerTakeover.swift:199–205`), and rows 1–12 take no
  lease (`DevSession.swift:318–327`). So every run first gives the controller back and waits for the restore, unless its
  template says `"underHold": true` (rows 22–24); the hold sets up again when the run ends.
- **The in-flight file** is written at both `dev-runs/.controller-inflight` (older builds look only there) and
  `state/.controller-inflight` until the next plan removes the old path.

### The engine in software mode (P2; Swift, App path)

The engine sees byte 15 bit 0x02 in every frame and needs no message from the app:

- **Paddles and SAX:** while the bit is set, a paddle or SAX key on `.builtIn` sends its echo item (the button its own
  report carries: `buttons[...]`, `ControlMapping.swift:440`), as an explicit output would. Stored mappings keep `.builtIn`.
  Such a mapping needs GDHM v2, which driver 24 does not carry, so `remapLimit` refuses it and `TapSupervisor` stands the
  driver down quietly: **the App path drives while the hold is on** (question 2), and the driver again when it ends.
- **The echo filter** (`EchoFilter.swift:104–143`, `VirtualPadSink.swift:528–533`) is skipped while the bit is set (no echo
  arrives), so a real D-pad press during a paddle hold is not hidden.

### The profiles (P4)

`envision-pro-profiles.json` in the data folder, the source of truth; `envision-pro-mapping.json` is rebuilt from it at
launch and on every switch:

```json
{ "schema": 1,
  "profiles": [ { "id": "<uuid>", "name": "Default", "colour": "#39c16c", "outputs": { …ControlMapping.outputs… } } ],
  "apps": [ { "match": { "bundleID": "com.nvidia.gfnpc.mall", "path": "/Applications/GeForceNOW.app", "name": "GeForce NOW" },
              "profiles": ["<id>", "<id>"] } ],
  "otherApps": ["<id>"] }
```

- **A profile is a name, a colour and the outputs only.** The learned bindings (`buttons`, `sticks`, `physicalBits`)
  stay shared in the mapping file, so a re-learn is never lost by a switch. The mapping the engine gets is the shared
  bindings plus the active profile's outputs. G2–G4 on `builtIn` keep the volume, as today; Profiles mode shows it as a
  switch.
- **State apart:** `state/profiles-state.json` keeps the active profile and the last profile used per app, so a switch
  never touches the profiles file or its backups.
- **Backups:** `profile-backups/` on content edits only (last 40). A switch writes the mapping file without the backup
  rule (`MappingStore.save`'s rule would otherwise push the owner's older backups out within an evening). The migration
  copy is kept apart, outside the 40.
- **Migration:** the first launch with profiles copies the mapping file to `profile-backups/migration-<date>.json`, then
  makes "Default" from its `outputs` (none today), colour Green, `otherApps: [Default]`, no apps. The mapping file's
  meaning is unchanged; nothing else changes until the owner turns the hold on.
- **A new profile ("+")** is a copy of the app's current profile, with the next free colour.
- **Per device:** the file names and the keys used (Profile, G1…G5, the bar's LED) come from the device's hardware
  description, not from hard-coded SCUF ids.

### Switching (P5)

- **One writer:** a switch sets `device.mapping` on the main actor (its `didSet` saves the file, `EnvisionProDevice.swift:97–104`),
  never the file directly. Mapping mode edits the active profile's outputs.
- **Not while editing:** Profile presses and app changes are ignored while Mapping, a learn, Profiles mode, Edit layout
  or a Developer run is open.
- **Software events outside Developer mode:** `EnvisionProDevice.handle` routes report 0x03 to a `ProfileKeys` reader
  (bits from the hardware description) as well as to the Developer tap.
- **Profile short press:** on Profile's release, if no G1…G5 went down while it was held, step to the next profile of the
  app in front (wrapping). **Profile + G1…G5:** on that G key's press while Profile is held, jump to position 1…5 of the
  app in front's list; Profile's release then does nothing. A position with no profile does nothing.
- **The app in front:** `NSWorkspace.frontmostApplication` at start, then `didActivateApplicationNotification`. Matched by
  bundle identifier, else by executable path. GDHub itself never switches. An app with its own list goes to the profile
  last used there this session, else its first (question 4); any other app uses `otherApps` (question 3). Wine,
  CrossOver and Parallels are one app each, as GeForce NOW and Shadow are.
- **A switch:** the state file, `device.mapping` (shared bindings + the profile's outputs), the bar's colour.
- **The engine's "Profile held" rule** (only while byte 15 bit 0x02 is set in the same report, so it never acts in the
  controller's own mode):
  - While Profile (button 17) is down, the pad gets nothing from G1…G5.
  - G2–G4's media keys: a temporary set in `ConsumerKeyMute`, combined with the mapping's set; switched on at Profile-down
    only when no G2–G4 is down, and off only when Profile and every G key pressed during it are up. A G key that went down
    during Profile stays silenced until its release. The fast path keeps the service it found, runs at a higher priority
    and skips the read-back; its timing is measured in P5's tests and in row 24.
  - If row 24 shows the switch-off too slow, the fallback is: G2–G4's media keys off for the whole hold, and the app sets
    the volume itself (CoreAudio; exact, but without the Mac's volume display). That would need the owner's word.
- **Profile is reserved** while the hold is on: Mapping mode hides it (hidden, not greyed).

## Templates (each a Developer-mode template; Back always there; every ask has a "nothing happened" answer near the top)

| Row | Id | Title | Phase | What it answers |
|---|---|---|---|---|
| 19 | `hw-light-rewrite` | Controller lights: how long a colour stays | P1 | Software mode + keep-alive; one write at about 20 s and none for 60 s (does a write restart the 16 s?); then writes every 12, 8 and 4 s for 60 s each; the owner presses when it goes off. Give-back with the lights handle left open: the rainbow, or the profile colour? |
| 20 | `hw-every-control` | Controller keys: every control in software mode | P1 | Each control (D-pad, A B X Y, LB RB, LT RT, sticks and their presses, View, Menu, Start, the paddles, SAX, G1–G5, Profile) once in the controller's own mode and once in software mode with the hold's table: report 0x06 and the software event bit. Settles the bytes at 0 (0, 15, 24, 25), the hardware description's missing names and H6's bit 16. G5 pressed twice in each mode; the owner says whether the light or anything else changed (eco mode, ZeroCue's comment), and the end note says an eco toggle may outlast the restore |
| 21 | `hold-check` | GDHub holds the controller | P3 | Under the hold: the bar stays lit 2 min; the controller switched off and on, set up again; GDHub hidden behind a full-screen app for 10 min, the bar still lit and the mode held; paddles and SAX send their buttons; G2–G4 change the volume; the setting turned off gives the controller back |
| 22 | `profiles-switch` | Profiles: Profile and Profile + G1…G5 | P7 | A test profile set of three (red, blue, white; B on A in one): short presses step and wrap; Profile + G1…G3 jump; the bar and the pad follow |
| 23 | `profiles-front-app` | Profiles: the app in front | P7 | The test set bound to Finder: the owner switches to Finder and back; the bar and the pad follow |
| 24 | `profiles-combo-fast` | Profiles: Profile + G2 as fast as you can | P7 | Ten fast Profile + G2 combos: the volume does not move, the pad gets nothing from G2 |

**Test profiles never touch the owner's files for good:** rows 22–24 copy the mapping file and the profiles state first,
leave a marker (as `DevInputPathControl` does), and put both back at the end of the run and, after a crash, at the next
launch. **Back fix first (P1):** a Back past a step that changed the controller restores first and redoes every op up to
the step landed on (the open item from H5); the reader marks an attempt that ran after such a Back.

## UI (P6; from the approved mockup)

On the existing screen, the owner's rules: a click on a label or chip opens a plain menu; a mode like Edit layout and
Mapping; hidden, not greyed; the way out at the top.

- **Profile chip** in `ControllerStatusStrip`, where the profile dot is now: `● Racing · GeForce NOW ▾`. Its menu: the
  app in front's profiles, numbered 1…5 with a tick on the current one; "Edit profiles…".
- **Profiles mode** (toolbar, beside Edit layout and Mapping; a `ModeGate` mode; shown when the setting is on, so profiles
  can be edited while the controller is off): one row per app (the apps with their own list, then "Any other app"), each
  a sideways-scrolling row of profile chips (number, colour dot, name) and "+". A chip's menu: Rename, Colour ▸
  (swatches), Edit mapping (opens Mapping mode on that profile), G2–G4 change the volume ✓, Move left / right, Remove from
  this app, Delete (each hidden where it cannot apply). "+ Add app" lists the running apps. "Done" at the top.
- **Mapping mode** edits the profile shown on the chip.
- **Controller menu:** "Let GDHub run the controller" ✓, "Open GDHub at login" ✓ (opens hidden, without the window), the
  profile list, the sleep presets, "Give the controller back its own settings".
- The bar and the other profile lights on the picture show the profile's colour.

## Safety rules (they hold in every phase)

1. Nothing is written to the controller until the owner turns "Let GDHub run the controller" on (or says yes in a
   Developer run). Every write has its restore: mode 1 and the table exactly as first read; a table that differs from that
   copy is never adopted.
2. The owner's mapping is never lost: migration keeps its own copy; edits keep backups; tests use their own folder; test
   profiles are put back after a run and after a crash.
3. Before every install, the layout, mapping and profiles files are copied and compared after the relaunch.
4. No driver change, no `Dext/` or `Shared/` edit; no disassembly; no sudo.
5. One holder of the controller at a time; the hold gives way to every Developer run except those built to run under it.
6. Every hands-on check is a saved template (rows 19–24), run from the picker, named by number and title.

## Risks

- **The light timer and flash wear.** Writes every few seconds for hours; inferred to be RAM. If row 19 shows the light
  needs a write more often than every 4 s, the plan stops for the owner.
- **The App path drives the pad while the hold is on.** It passed rows 1–7 and T8's latency checks; the driver takes over
  again when the hold ends.
- **G5 may toggle eco mode at 1 in software mode.** If row 20 shows it, G5 stays at 0 (it then reaches only the app:
  combos still work, the pad never sees it).
- **A front app that streams several games** (GeForce NOW, Shadow, also Wine/CrossOver/Parallels): the Mac cannot tell
  the games apart; the owner picks with Profile or Profile + G1…G5.
- **The rainbow after a give-back** and the swallowed first Profile press (H2, H4, H6), each time the hold ends.

## Questions for the owner

1. **Hold in the GDHub app** (it must be running; the window may be closed; "Open GDHub at login" offered), **or move it
   into the background engine first** (works from login without the app; a larger change with a new link between the two,
   and a later start)? v2: the app.
2. **While the hold is on, the app (not the driver) drives the virtual pad**, because the paddles must be sent by the app
   until a later driver update. OK?
3. **An app without its own profiles** (Finder, a browser, a game not set up): use "Default", or keep the last profile?
   v2: "Default".
4. **Switching to an app with several profiles:** the one last used there, or always its first? v2: the last used this
   session.

## Answers

Not yet given.

## Not in this plan

The hold in the engine; per-game detection inside GeForce NOW, Shadow or Wine; Mac functions on keys (the next feature
after this one); lights other than the bar (U1: indexes 1–8 show nothing); effects or animation; onboard profile writes;
U7; the driver update that would let the driver drive under the hold (remap step 2, S5–S7).

## Review (v1 → v2)

An independent read-only review of v1 against the code (2026-11-29): 16 findings, 1 blocker, 9 major, 6 minor. Two were
spot-checked here before folding in (App Nap: `PadActivity` holds its opt-out only while the window's own pad is
published, `DriverManager.swift:423–431`; the centre power button is Start, button 11, in
`docs/protocol/envision-pro-receiver.md`, so H6's bit 16 is not known to be "power"). All 16 are folded in:

| # | Severity | Finding | Where it went |
|---|---|---|---|
| 1 | blocker | The keep-alive and light timers run on the main queue; App Nap in engine mode; a lapse is noticed only at off/on | The hold: "No App Nap", "Lapses are noticed"; row 21's 10-minute full-screen step |
| 2 | major | A profile held the whole `ControlMapping`, so learned bindings would be lost on a switch | The profiles: outputs only, bindings shared |
| 3 | major | Migration "unchanged" contradicted explicit paddle outputs; `.builtIn` stays selectable | The engine in software mode: `.builtIn` → echo item at run time; stored mappings unchanged |
| 4 | major | The volume switch-off is slow, has no API, can leave a key stuck, and would act in own mode | Switching: the temporary set, its rules, only with the mode bit; row 24; the fallback |
| 5 | major | `begin` refuses under any lease; rows 1–12 take no lease | The hold: "Developer runs", `underHold` |
| 6 | major | Test profiles would overwrite the owner's mapping file | Templates: copy, marker, put back after the run and after a crash; safety rule 2 |
| 7 | major | Bytes 0, 15, 24, 25 also 0; View, Menu, Start, paddles, SAX unnamed; bit 16 unclear | Row 20; set-up step 3 |
| 8 | major | Switch writes would push the backups out; `active` in the profiles file | The profiles: state apart, backups on edits only, migration copy apart |
| 9 | major | Two writers of the mapping file; switches during edits | Switching: one writer, not while editing; the profiles file is the source |
| 10 | major | The lease clears its copy on every unasked restore; re-reading may adopt a changed table; the write is unchecked | The hold: set-up steps 1 and 3; which reasons set up again |
| 11 | major | Other copies, display-only, in-app mode, the in-flight file's move | Who holds; the in-flight file at both paths |
| 12 | minor | The echo filter keeps hiding in software mode | The engine in software mode |
| 13 | minor | The sleep timer is refused while held | The hold: written inside the hold |
| 14 | minor | The rewrite contradicts "never on a timer"; does a write restart the 16 s; busy flag | Row 19's first step; the light |
| 15 | minor | The rainbow after every give-back; "once round" may miss | Row 19's give-back step; the give-back note |
| 16 | minor | Onboard slot reads, the front app at launch, matching by path, Wine/Parallels, `ModeGate`, Profiles shown by the setting, login opens hidden, scope | Switching, UI, the hold, the two halves with a stop between them |
