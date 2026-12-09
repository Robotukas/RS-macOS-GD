# App profiles per game: the engine holds the controller and switches the app's own profiles

Status: **plan v5 (2026-12-01): v4 approved 2026-11-30 ("Apprall"); v5 adds phase K, keyboard and mouse on controls,
at the owner's word, and moves the days of play into P7.** K's menus need the owner's OK on mockup
`docs/mockups/keyboard-mouse.html` before their UI code.
- v1 was made from the controller tests' answers (U1–U6, `docs/research/controller-hardware-vs-app.md`, "Questions for
  this controller") and a read-only map of the code.
- v2 folded in an independent review of v1 (16 findings).
- v3 followed the owner's answer that the background engine holds the controller.
- v4 folds in an independent review of v3 (16 findings). The move of the controller connection into the engine is now
  its own plan, `docs/plans/controller-in-engine-plan.md` (C0–C4). This plan depends on it.

Next: the owner's OK on both plans and on the mockup. Mockup: `docs/mockups/app-profiles.html` (v1b: v1 without the
"Open GDHub at login" item, since the engine runs from login; not commented on yet).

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

Three parts, each ending in something the owner uses; the next starts only on the owner's word:
- **The checks** (P1), in today's architecture.
- **The move** (the other plan, C1–C4).
- **The hold** (P2–P3): the engine keeps the controller in software mode with the bar in one colour, and the owner plays
  with it for a few days.
- **The profiles** (P4–P8), with **keyboard and mouse on controls** (K, added 2026-12-01).

| # | Phase | Title | Exit | Status |
|---|---|---|---|---|
| 1 | P0 | Plans, reviews, mockup, the owner's OK | Both plans reviewed and folded in; the owner's answers quoted in "Answers"; mockup approved | ✅ done 2026-11-30 00:37 (the owner: "Apprall": both plans and mockup v1b approved; work through the phases, stop only where the owner's hands are needed, push after each phase) |
| 2 | P1 | Hardware checks the hold leans on (rows 19, 20); Back fixed in Developer mode (app-only install, today's architecture) | Every control's report and event bit in software mode with the hold's table; the 0 bytes decided; the light's rewrite rule; the rainbow after a give-back; the hardware description corrected | ✅ done 2026-11-30 17:48: built and unit-tested (1665 Swift + 180 Python tests); installed app-only 2026-11-30 01:07 on driver 24, layout and mapping equal to `pre-p1-1130-0106`. The first row 19 run (08:35, version 1) had too few answers and is not used; the answers fix (all rows 13–20) installed app-only 08:49 from branch `p1-answers` (3cc9335 = 9eff86a + the fix, none of C1/C2), layout and mapping equal to `answers-1130-0848`. **Row 19 done 09:19** ("Results": a colour written once stays; the hold writes it again every 30 s as insurance; the give-back closes the lights). The first row 20 run (09:47) stopped at Paddle outer left and is not used: LT was pulled while the step still waited for hands off, the 10 s with no press was not shown, and done steps were grey. Fixed (a655e82: done steps green, a press step that ran out amber, the 10 s as the ring, a press before Go counted) and installed app-only 10:04 from `p1-answers` (1050f71), layout and mapping equal to `run-fixes-1130-1003`. **Row 20 done 17:48** ("Results": every control's report and event bit; the hold's table stays G1–G5 at 1; nine key names added; G5 in own mode turns the bar off and on). |
| — | — | **The move** (`controller-in-engine-plan.md`, C1–C4) | Its own ledger | C1, C2 ✅; C3 ✅ (rows 13, 16, 17, 18 passed 18:36–18:41 through the engine); the SIGTERM restore is seen at the first install with the hold on; C4 docs planned |
| 3 | P2 | The hold in the engine: the setting, set-up on every "on", the bar colour, the edge reader, the engine's software-mode rules (app-only install) | Tests green with the fake controller; installed; layout and mapping equal to their copies | ✅ done 2026-11-30 18:45: built, tested (1934 Swift + 190 Python), installed with C3 (ad0eb14, main) on driver 24, layout and mapping equal to their copies; HoldParameters from rows 19 and 20 (the colour again every 30 s as insurance, the give-back closes the lights, the table G1–G5 at 1); the setting "Let GDHub run the controller" off until the owner turns it on; nothing changed on the controller |
| 4 | P3 | The owner lives with the hold (row 21, then a few days of play) | Row 21 passes; the owner's word that games, paddles, G keys, volume and the bar are right with the hold on | ✅ done 2026-12-01: row 21 passed (2026-11-30) and the bar is green (2026-12-01). The days of play move into P7: the owner, 2026-12-01, "Why don't we make profiles, ability to assign keyboard buttons or mouse? After this I will test for couple days and we fix dring gameplay" |
| 5 | P4 | The app in front, seen from the engine (a measured check), and the profiles model, store, composer and migration | A front-app source that keeps the engine's isolation rules, measured; tests green; "Default" holds the owner's outputs unchanged | ✅ done 2026-12-01: installed with P6 (12:55); built 2026-12-01, not installed: P4a (model, store, composer, migration) ceb94bd; the source (1) measured 2026-12-01 and built with P5 |
| 6 | P5 | Switching in the engine: Profile, Profile + G1…G5, the app in front, the "Profile held" rule | Tests green; no G-key output and no volume change during a combo | ✅ done 2026-12-01: installed with P6 (12:55); built 2026-12-01 (not installed): `FrontAppWatcher` (window list once a second, utility queue), `ControllerFrameEdges` (short press, Profile + G, the hold's pad mask and mute logic), `ProfileSwitcher` + `EditingLevel` (link command `setEditing`, ends with the connection), `ConsumerKeyMute.setTemporary` (fast path); the "Profile held" timing is measured in row 24 |
| 7 | K | Keyboard and mouse on controls: the outputs, the engine's event poster, the Accessibility permission, the reach check (row 25) | Tests green; every held key and button let go on every stop; row 25 built | ✅ done 2026-12-01: installed with P6 (12:55); built 2026-12-01, not installed: the engine side (6f50059) and row 25 `keys-mouse-reach`; the UI is in P6 |
| 8 | P6 | UI: the profile chip, Profiles mode, the Controller menu, the keyboard and mouse menus (app-only install) | Built from the approved mockups; installed; layout, mapping and profiles equal to their copies | ✅ done 2026-12-01 12:55: built from mockup v8 (P6a 685ab32, P6b 738c5ca; 2311 Swift + 199 Python tests) and installed app-only (`--same-build`, driver 24) with P4, P5 and K; layout and mapping equal to their copies in `p6-install-1201-1253`; the profiles file made by the migration (Default, #00FF00, `profile-backups/migration-2026-12-01-1255.json`); the engine ran 30 s with runs 1 and no crash report; the hold set up again (held, green, set-ups 1) |
| 9 | P7 | Owner runs rows 22–25, then plays for a couple of days; fixes during play | Every step passes; the owner's word that games, paddles, G keys, volume, the bar, profiles, keys and mouse are right | ▶ current: the owner runs rows 22–25 (Developer picker 22–25) and plays for a couple of days; fixes during play |
| 10 | P8 | Results, docs, HANDOFF | Committed and pushed | planned |

App-only installs throughout (`scripts/build-xcode.sh --no-open --release --same-build`, which also reinstalls the engine
agent, then `open /Applications/GDHub.app`); driver build 24, `Dext/`, `Shared/` and project.yml's driver block untouched.
Before every install: copy `envision-pro-layout.json`, `envision-pro-mapping.json` and (from P4) `envision-pro-profiles.json`
to `~/GDHub-rollback/`, compare after the relaunch. Tests never touch the real data folder.

## What the tests already settled (and what they mean here)

- **Software mode is the price of everything here.** The light can be set only in software mode (U2), and in software
  mode Profile does not step the onboard profile (U3/U4). So the controller stays on one onboard profile, and the app's
  profile is the only one that changes.
- **Software mode must be held:** about 60 s without host traffic and the controller is its own again (U3); the
  keep-alive (`12` to targets 8 and 9 every 10 s) holds it. Switching off and on undoes it all (U6). Report 0x06 byte 15
  bit 0x02 shows the mode in every report (H3), so a lapse can be seen without asking.
- **A hold that ends without a restore** (a crash, a cut-short logout) is not dangerous, but it is not invisible:
  - The mode and the keys come back as the controller's own within about a minute: software mode lapses, and the key
    table, still written, is ignored in the controller's own mode (U5).
  - The bar stays dark (H3's lapse: "the owner saw the lights off") or plays the moving rainbow after a give-back (H2)
    until Profile goes round or the controller is switched off and on.
  - An eco toggle on G5 (if row 20 finds one) outlasts both.
  - The backstop is the in-flight file and the restore at the next launch.
- **The light goes off about 16 s after software mode begins** (U2) when the app has sent no colour. Row 19 (2026-11-30 09:19, version 2) answered it: the light that goes off after software mode begins is the controller's own colour, which it drops when the app has sent none (1–4 s in that run). A colour the app writes once stays on for the whole 90 s (twice), and writes every 12, 8 and 4 s never made it blink (34 writes, none refused).
  So the hold writes the colour right after software mode, and again every 30 s only as insurance (`HoldParameters`).
- **The key table:** the owner's has G1–G5 at 0, which in software mode removes them from report 0x06 and silences
  G2–G4's media keys. Bytes 0, 15, 24 and 25 are 0 too. Profile is 1: in software mode it shows in report 0x06 (button 17,
  byte 14 0x01) and as software event bit 31, and does not step the onboard profile (H4, H5's second pass). The table
  stays written until the controller is switched off (U6).
- **Software events** (`03 01 02 <mask>`) come in software mode for keys at 0 and at 1 (H3, H5); bit n is key-table
  position n (H4). Seen so far only for A, paddle outer right, G2–G4, Profile and one other control (bit 16, H6).
- **Software mode removes the paddles' echo** (H3, measured on paddle outer right): a paddle then sends only its own bit.
  A paddle left on "Controller's profile" (`.builtIn`) reaches the pad only through that echo
  (`PassthroughPadMapper.swift:10–13`), so it would be dead in a game. SAX losing its A/B echo is inferred (row 20).

## Design

After the move (`controller-in-engine-plan.md`), the engine owns the controller connection on `ControlActor`, the app
talks to it over the link, and the engine's isolation rules stay (no `@MainActor`, `NSWorkspace`, AppKit or SwiftUI, no
`beginActivity`). Those rules are also why the engine's timers do not nap (`ProcessType` Interactive): v2's review found
napping to be the hold's blocker in the app.

### P2: the hold in the engine

A long-lived lease owned by "profiles" in the engine's `ControllerTakeover`.

- **Consent:** the setting "Let GDHub run the controller", off at first. The engine stores it; the app sets it over the
  link from the Controller menu. Turning it on is the owner's OK for the writes below. "Give the controller back its own
  settings" turns it off and restores.
- **When the hold sets up:** on every controller "on" while the setting is on: launch, retry, power-on, wake, reconnect, or
  a software-mode lapse. "On" means active *and* interface 4 present: interfaces 3 and 4 match separately, so `.active`
  can come first.
  - Power cycle, launch, retry and wake set up again. (Today every reason the owner did not ask for ends a lease,
    `ControllerTakeover.swift:610–630`.)
  - Mac sleep, SIGTERM, the menu item, the setting turned off and a fast-user switch-out end it.
  - A set-up counter is kept on disk: more than five set-ups in two minutes (an engine respawn loop) pause the hold with a
    note.
- **The set-up steps:**
  1. Read the key table. The first accepted reading is the restore copy, kept across set-ups. A later reading is
     accepted if it equals that copy (then step 3 writes the hold's table), or if it equals the hold's own last written
     table (after a lapse or a wake without a power cycle the table is still written; step 3 then reads it back only).
     Anything else stops the hold with a note; it never adopts a changed table as the owner's.
  2. Software mode.
  3. Write the hold's table (from P1: G1–G5 at 1, and any other 0 byte that row 20 shows must be 1), then read it back.
     If the two differ, give the controller back and say so (H4 run 1's open once failed with −2).
  4. Keep-alive on; write the bar in the active colour (LED index 0, U1).
- **The edge reader** (on `vhidQueue`, in the engine's frame path): a precomputed bit test for Profile, G1–G5 and byte 15
  bit 0x02. It allocates nothing and hops to `ControlActor` only on a change. P5's switching uses it too.
- **Lapses:** the edge reader counts a lapse only after bit 0x02 was seen set in this set-up, and not during a restore.
  On a lapse while the hold is on, the engine sets up again, at most once per 10 s, and stops with a note after three
  lapses in a minute.
- **The light:** written again by the rule row 19 finds, and on every colour change, without raising a busy flag.
  - The research doc's "never on a timer" assumed a stored write. Colours are not kept by the controller (U6; OpenLinkHub
    issue #519), so a rewrite is treated as a RAM write [inferred]; the risk stays listed.
- **The sleep timer** is written inside the hold, without the closing mode-1 step, so the presets keep working.
- **The onboard slot:** while the hold is on, the 60 s reads of property 0x6E and the read after a Profile press stop. The
  menu and the picture show the app's colour.
- **Give back:** the converging restore as today.
  - If row 19 shows that leaving the lights handle open avoids the moving rainbow, the give-back does that.
  - Otherwise its note says "press Profile until the colour is back" (the first press is often swallowed, H4/H6).
  - Every install now gives back and sets up again (the engine restores on bootout), so it brings both.
- **Developer runs:** every run first gives the controller back and waits for the restore, unless its template says
  `"underHold": true` (rows 21–24); the hold sets up again when the run ends.
  - Today `begin` refuses under any lease (`ControllerTakeover.swift:199–205`), and rows 1–12 take none
    (`DevSession.swift:318–327`).
- **Paddles and SAX under the hold.** The stored all-`.builtIn` mapping fits GDHM v1: `MapBlobEncoder.limit` returns nil
  when `outputs` is empty (`MapBlobEncoder.swift:173–174`). So the driver would keep driving with dead paddles, and a
  per-frame rule in the shared C core would mean editing `Shared/`.
  - Instead, while the hold is on, the engine composes `.builtIn` on the six echo keys into `.pad(echoItem(id))`
    (`ControlMapping.swift:440`).
  - `limit` then refuses the mapping ("cannot hide the controller's own press"), `TapSupervisor`'s stand-down runs, and the
    sink falls back to the Swift mapper (`VirtualPadSink.swift:560–575`): **the App path drives while the hold is on** (the
    owner's answer 2).
  - `invalidateMapping()` is called on every hold on and off; the driver drives again when the hold ends.
  - Through a lapse the paddles stay right: the echo comes back, and the echo filter hides it for a remapped key.
  - While bit 0x02 is set, the Swift sink skips the echo filter's freeze per frame (`EchoFilter.swift:104–143`), since
    no echo arrives.

### P4: the app in front, from the engine

`NSWorkspace` is barred from the engine (engine-agent plan §3.4). P4 measures each source with Game Mode on, using:
- the engine meter's `napped` and `vhidPrio`;
- `lsappinfo`;
- the runningboardd identity capture (engine-agent plan §8.2, check 3).

The sources, in order:

1. `CGWindowListCopyWindowInfo` once a second (the frontmost layer-0 window's owner PID, then `proc_pidpath`). It opens a
   WindowServer connection. The frontmost window is not always the active app (full-screen Spaces, apps activated
   without windows). **Chosen (measured 2026-12-01, see K): no RunningBoard tracking, about 1 ms a call.**
2. A tiny second LaunchAgent (`GDHub --front-app`) that runs `NSWorkspace` with a run loop and sends each change to the
   engine over XPC. The engine stays clean, and it works without the app.
3. The app sends the front app over the link while it runs.

If only (3) passes, the owner decides. P5's CoreAudio fallback, if ever needed, goes through the same check.

### P4: the profiles and the composer

`envision-pro-profiles.json` in the data folder; the app writes it, and the engine watches it (as `MappingWatcher` does):

```json
{ "schema": 1,
  "profiles": [ { "id": "<uuid>", "name": "Default", "colour": "#39c16c", "outputs": { …ControlMapping.outputs… } } ],
  "apps": [ { "match": { "bundleID": "com.nvidia.gfnpc.mall", "path": "/Applications/GeForceNOW.app", "name": "GeForce NOW" },
              "profiles": ["<id>", "<id>"] } ],
  "otherApps": ["<id>"] }
```

- **A profile is a name, a colour and the outputs only.** The learned bindings (`buttons`, `sticks`, `physicalBits`)
  stay shared in `envision-pro-mapping.json`.
- **One composer type, used by both processes:** shared bindings + the active profile's outputs (+ under the hold, the
  echo keys' `.builtIn` as their echo item).
  - The engine's `MappingWatcher` callback, which calls `core.setMapping` and `volumeKeys.update` directly today
    (`EngineService.swift:129–133`), goes through it.
  - The app adopts the composed mapping for display *without saving* (`EnvisionProDevice.mapping`'s `didSet` saves today,
    `EnvisionProDevice.swift:97–104`, and `MappingStore.save` keeps backups when `outputs` change).
  - Developer mode's `requires.mapping` and the run header (`DevSession.swift:299–300`) see the composed mapping.
  - **A switch writes no file**, so it races no edit and pushes out no backup.
- **Edits split:** outputs to the profiles file, learned bindings to the mapping file. Mapping mode edits the active
  profile's outputs.
- **State:** the engine keeps the active profile and the last profile used per app in `state/profiles-state.json` and in
  its status file.
- **Backups:** `profile-backups/` on content edits only (last 40); the migration copy is kept apart, outside the 40.
- **Migration:** the first launch with profiles copies the mapping file to `profile-backups/migration-<date>.json`. It
  then makes "Default" from the file's `outputs` (none today), colour Green, `otherApps: [Default]`, no apps. The mapping
  file keeps its meaning (its `outputs` stay as the shared file's until the owner edits).
- **A new profile ("+")** is a copy of the app's current profile, with the next free colour.
- **Per device:** the file names and the keys used (Profile, G1…G5, the bar's LED) come from the device's hardware
  description.

### P5: switching in the engine

The engine has everything locally: the edge reader, report 0x06, `ConsumerKeyMute`, the pad.

- **Profile short press:** on Profile's release, if no G1…G5 went down while it was held, step to the next profile of the
  app in front (wrapping).
- **Profile + G1…G5:** on that G key's press while Profile is held, jump to position 1…5 of the app in front's list;
  Profile's release then does nothing. A position with no profile does nothing.
- **The app in front:**
  - An app with its own list goes to the profile last used there (the owner's answer 4), else its first.
  - Any other app uses `otherApps`, "Default" (answer 3).
  - GDHub itself never switches.
  - Apps are matched by bundle id, else by executable path.
- **Not while editing:** the app sends "editing" as a level over the link while Mapping, a learn, Profiles mode, Edit
  layout or a Developer run is open. Switches wait while it is set; it clears when the app's connection ends.
- **A switch** recomposes the mapping for the pad path, writes the bar's colour, and updates the state and status files.
- **The "Profile held" rule** acts only while byte 15 bit 0x02 is set in the same report, so never in the controller's
  own mode:
  - While Profile (button 17) is down, the pad gets nothing from G1…G5.
  - G2–G4's media keys use a temporary set in `ConsumerKeyMute`, combined with the mapping's set.
    - It switches on at Profile-down only when no G2–G4 is down, and off only when Profile and every G key pressed
      during it are up.
    - A G key that went down during Profile stays silenced until its release.
    - The fast path keeps the service it found, runs at a higher priority and skips the read-back.
    - Its timing is measured in tests and in row 24. An engine respawn clears a leftover temporary set (`applied` starts
      empty).
  - If row 24 shows it too slow, the fallback is G2–G4's media keys off for the whole hold, with the engine setting the
    volume itself (CoreAudio). That is exact but loses the Mac's volume display, and it needs the owner's word.
- **Profile is reserved** while the hold is on: Mapping mode hides it (hidden, not greyed).

### K: keyboard and mouse on controls (added 2026-12-01)

The owner, 2026-12-01: "Why don't we make profiles, ability to assign keyboard buttons or mouse? After this I will test
for couple days and we fix dring gameplay". This was "Mac functions on keys", listed under "Not in this plan" as the next
feature. The design is the subset of `output-layer-plan.md` §3 (route R2, `CGEventSink`) that a control's menu needs; macros,
turbo, layers and long or double presses stay out.

- **What a control can send** (`ControlOutput` gains three cases; profiles store them like any other output):
  - `.key(KeyChord)`: one key plus any of ⇧ ⌃ ⌥ ⌘. Stored as the HID usage (page 7, or page 12 for media keys) and the
    modifier set, on disk `key:<usage>` with `+shift`, `+control`, `+option`, `+command`; shown by the key's name in the
    current keyboard layout (`UCKeyTranslate`; this Mac's layout is British ISO, so the § and ` keys are checked).
  - `.mouse(MouseButton)`: left, right, middle, back, forward. A held control holds the button, so a drag works.
  - `.wheel(WheelStep)`: up or down, one notch on the press, then repeated while held.
  - Sticks (not remappable today) get a choice of their own: the game pad's stick (as today), **Mouse pointer** (slow,
    medium or fast), **W A S D keys** or **Arrow keys** (from output-layer §3.5: pointer inner dead zone 0.08, curve m², the
    fraction of a pixel carried over; the four keys at 0.35 with a 0.15 dead zone).
  - Triggers send their key or button when pulled past half and let go below 0.45.
- **A control that sends a key or mouse button sends nothing to the pad.** `MapBlobEncoder.limit` refuses such a mapping
  (the driver cannot post keys), so the App path drives, as it does under the hold.
- **The poster:** CGEvents from a `.hidSystemState` source, posted at the HID tap, tagged in `kCGEventSourceUserData`;
  mouse moves carry their deltas (`kCGMouseEventDeltaX/Y`), and a held button moves as a drag.
  - In the engine, on its own serial queue, if posting keeps the engine out of RunningBoard's tracking (engine-agent plan
    R12; measured on the first install with `runningboardd`'s identity capture and the engine meter). If it does not, a
    small helper (`GDHub --poster`, a second LaunchAgent) posts, and the engine sends it the events over XPC.
  - **Every held key and button is let go** when the controller goes off or sleeps, the profile switches, the mapping
    changes, the hold ends, the engine stops, and at the engine's next start after a crash (a small journal of what is
    held, in `state/`).
  - **Nothing is posted while GDHub itself is in front**, so a press in Mapping mode never types or clicks in GDHub.
- **Measured 2026-12-01 (a throwaway launchd probe, `com.rsugd.frontprobe`, no NSApplication, ProcessType Interactive):**
  - `CGWindowListCopyWindowInfo` each second: about 0.5–3.7 ms a call (50 ms the first), the front layer-0 window's owner
    matched `lsappinfo front`, no Screen Recording permission needed; runningboardd wrote no line about the probe and its
    darwin priority stayed 0. So P4's front-app source is (1), in the engine, once a second, off `vhidQueue`.
  - One mouse-move event posted while the probe was **not** trusted: dropped, and macOS put up its Accessibility dialog
    (`universalAccessAuthWarn`) for the probe. So **the engine never posts until `CGPreflightPostEventAccess()` is true**;
    only the app asks (`CGRequestPostEventAccess`), at the moment the owner picks the first key or mouse output. Still to
    measure: a trusted engine posting, under Game Mode (the first install with K).
- **Permission:** posting needs GDHub turned on in System Settings → Privacy & Security → **Device Control and Data
  Access** on macOS 27 (**Accessibility** on macOS 14–26; seen on 27.0.1, where Privacy & Security has no Accessibility
  row any more and the `Privacy_Accessibility` link opens Device Control and Data Access). Every screen takes the name
  from `PostEventPermission.listName` (`CGPreflightPostEventAccess`; the app asks with `CGRequestPostEventAccess` when the first key or mouse output is picked).
  The app is signed with the team identity, so the grant lasts across builds. Until it is granted those controls do
  nothing, and the menu and the status strip say why, with a button that opens the right page.
- **Where it may not reach:** GeForce NOW reads the keyboard and mouse straight from the devices (output-layer §1: its
  `HIDKeyboardManager` and `HIDRawMouseManager`), so posted events may not reach a GFN stream; Shadow is not known. The
  "Direct mouse input" setting output-layer §1 took from NVIDIA a_id 4868 is **not in GeForce NOW 2.0.90 for the Mac**:
  none of its 33 interface language files names it (checked 2026-12-01, after the owner asked on row 25 v1's step "did you
  actually check is is exisit Direct mouse input off?"); its only keyboard settings are the keyboard layout, the native
  keyboard input and clipboard paste. Row 25 v2 asks for GeForce NOW once, as it is. Row 25 asks in each place. If a place does not see them, the fix is a keyboard and mouse of GDHub's own driver
  (driverkit-dext-design D8): a driver update, which needs the owner's word first (safety rule 5).
- **Media keys** (`.key` on HID page 12): Volume up, Volume down, Mute, Play/Pause, Next track, Previous track, posted as
  the system-defined events a keyboard's media keys make.
- **UI** (in P6, from mockup `docs/mockups/keyboard-mouse.html` v2): a control's Mapping menu is its header, its built-in
  item if it has one, then four submenus, **Controller ▸** (the game pad outputs), **Media ▸**, **Keyboard ▸** (the
  current key, up to five recent keys, "Choose on the keyboard…") and **Mouse ▸** (Left click, Right click, Middle click,
  Back, Forward, Wheel up, Wheel down), then Nothing, Reset to default, Re-learn (the owner, 2026-12-01: "Group
  Controller, Media, Keyboard and Mouse into a sub-menu."). The submenus open to the side, as macOS submenus do (the
  owner on v2: "Instead you expanding down, I would make sideways menu."). "Choose on the keyboard…" opens an on-screen Mac keyboard
  (British ISO, plus F13–F19, Home, End, Page Up/Down, ⌦, Insert) where keys and ⇧ ⌃ ⌥ ⌘ are clicked with the mouse, so a
  combination macOS keeps for itself (⌘ Tab, ⌘ Space) can be chosen; a typed key works too (the owner: "pressing a macOS
  system key takes priority. Allow choosing keyboard buttons by selecting them with the mouse."). A stick's label opens
  the stick choice above. Labels show what is sent as short symbols on one line, the full words in a tooltip (the owner,
  2026-12-01, on v5's "Right stick → Mouse pointer (medium)": "Use symbols if you, because is too cluncky and also user
  can show detailed information in tooltip"): keys as the Mac's key symbols ("A → ⇧W", "G1 → ⌘⇥"), the mouse and wheel
  as a small mouse drawing with the pressed part filled (left half, right half, the wheel; the wheel with ↑ or ↓; ◀ or ▶
  on its side for Back and Forward; the owner: "where plenty symbols to show mouse which button is left, right, or
  middle"), drawn as template images, the pointer as a pointer symbol with ●○○ to ●●● for its speed, media keys
  as speaker and play symbols; the tooltip says it in words ("Right stick sends: Mouse pointer, medium speed"). A remapped G1–G5 shows only the symbol
  ("⌘⇥" at G1's place), since their labels sit too close for "G1 → …" (the owner: "Symbol only").
- **Engine side, built 2026-12-01 (no UI yet):**
  - Model: `Mapping/KeyChord.swift` (`KeyChord`, `MouseButton`, `WheelStep`, `PointerSpeed`, `StickKeySet`, the key-name table) and four new
    `ControlOutput` cases beyond `.key`, `.mouse`, `.wheel`: `.pointer(speed)` and `.stickKeys(set)`, **valid only on `left_stick` / `right_stick`**
    (disk `pointer:slow|medium|fast`, `keys:wasd|arrows`; a stick's default, the pad's stick, is `.nothing`). `ControlMapping.accepts(_:for:)` is
    the one rule; the sticks are in `stickIDs`, not in `remappableIDs` (the GDHM v1 pin and the 29 stay). A modifier-alone chord is usage 0 with
    modifiers (`key:7:0+shift`). A chord's modifier keys go down before its key and come up after it, as a keyboard does, so a game that
    reads the keys themselves sees ⇧ held while W is down.
  - `MapBlobEncoder.limit` refuses them ("A sends ⇧ W: keys and mouse are sent by GDHub, not the driver"); the Swift mapper leaves such a
    control, and a stick on the pointer or keys, at rest.
  - `Engine/Keys/`: `OutputRouter` (on the frame queue, from the frame the pad is given; one bool test while nothing is mapped), `OutputPoster`
    (own user-interactive queue), `CGEventSink`, `KeyCodes` (ISO: HID 53 § is `kVK_ISO_Section` 0x0A, HID 100 is the ` key 0x32), `StickMath`,
    `HeldJournal` (`state/held-outputs.json`, written before a key goes down). Media keys are NX_SYSDEFINED events built from CGEvent fields 83,
    149 and 150 (subtype 8, data1 = key type << 16 | 0xA or 0xB << 8, data2 = -1), checked against `NSEvent` in `CGEventSinkTests`.
  - The status carries `keysNeeded` and `keysAllowed`; the link has `postTestInput` (row 25's op, an operation with a 30 s deadline); the app has
    `PostEventPermission` for P6. GDHub in front comes from `FrontAppWatcher.onSelfFrontChange` (a look a second, so up to a second late; Mapping
    mode and the other editing states set the editing level at once and cover that gap). **The editing level covers only that gap (O7g,
    2026-12-09):** it holds keys back for 1.5 s after it was set (`OutputPoster.editingGraceNs`: the 1 s look, its 100 ms leeway and a margin); after
    that GDHub in front decides alone, so Mapping left on while the owner plays posts keys. A Developer run (`setDeveloperRun`) holds keys back whatever the time.

## Templates (each a Developer-mode template; Back always there; every ask lists every outcome)

**Answers rule (owner, 2026-11-30):** every ask lists every outcome the owner could see, in plain words: a "nothing
changed" answer near the top, then each kind of change (went off, blinked, changed colour, a moving rainbow, never came on,
already like that when the step began), then "Something else" and "Not sure". No answer is a bare "Now": a timed ask has
one answer per kind of change, pressed when it happens (the run keeps the time of any answer), and moves on by itself when
nothing changes. `DevControllerTemplateTests.testEveryQuestionHasAnAnswerForEveryOutcome` checks rows 13–20; the branch's
template tests check row 21. The first row 19 run (2026-11-30 08:35, version 1: "Now" or one other answer) is not used.

| Row | Id | Title | Phase | What it answers |
|---|---|---|---|---|
| 19 | `hw-light-rewrite` | Controller lights: how long a colour stays | P1 | Software mode + keep-alive. One write at about 20 s, then none for 60 s: does a write restart the 16 s? Then writes every 12, 8 and 4 s, for 60 s each, with the owner pressing when the light goes off. Last, a give-back with the lights handle left open: the rainbow, or the profile colour? |
| 20 | `hw-every-control` | Controller keys: every control in software mode | P1 | Each control once in the controller's own mode and once in software mode with the hold's table: D-pad, A B X Y, LB RB, LT RT, sticks and their presses, View, Menu, Start, the paddles, SAX, G1–G5, Profile. Records report 0x06 and the software event bit, which settles the 0 bytes (0, 15, 24, 25), the hardware description's missing names and H6's bit 16. G5 is pressed twice in each mode, and the owner says whether the light or anything else changed (eco mode, per ZeroCue's comment); the end note says an eco toggle may outlast the restore |
| 21 | `hold-check` | GDHub holds the controller | P3 | Under the hold: the bar stays lit 2 min; set up again after the controller is switched off and on, and after the Mac sleeps and wakes; after 10 min with a full-screen app in front, the bar still lit and the mode held; paddles and SAX send their buttons; G2–G4 change the volume; turning the setting off gives the controller back |
| 22 | `profiles-switch` | Profiles: Profile and Profile + G1…G5 | P7 | A test set of three profiles (red, blue, white; B on A in one): short presses step and wrap; Profile + G1…G3 jump; the bar and the pad follow |
| 23 | `profiles-front-app` | Profiles: the app in front | P7 | The test set bound to Finder: the owner switches to Finder and back; the bar and the pad follow |
| ~~24~~ | `profiles-combo-fast` | Profiles: Profile + G2 as fast as you can | P7 | **Retired 2026-12-01** (the owner: "If you press and hold Profile, and press g2 it always works"; the recording agreed, 120 of 120). Old runs still read. |
| 24 | `keys-mouse-reach` | Keyboard and mouse: where they reach | K, P7 | The owner opens each place in turn (TextEdit on the Mac, a text box in a GeForce NOW game, Notepad in Shadow; v1 asked for GeForce NOW twice, with a "Direct mouse input" setting the Mac app does not have); 5 s after Go GDHub types `gdhub`, moves the pointer in a square and right-clicks; the owner answers what came through, every outcome listed | Row 25 until 2026-12-01.

**Rows 22–25 built 2026-12-01 (not installed):** `profiles-switch` (18 steps: test set in; B in Red; Profile short press and the bar, B in Blue,
press and bar, press and bar (wraps); Profile + G3, G2, G1, G4, each with the bar; own profiles back), `profiles-front-app` (9: test set bound to
Finder; B in Red; Finder and the bar, B in Blue; a Profile press in Finder and the bar; another app; Finder again (last used there); own profiles
back), `profiles-combo-fast` (7: test set in; ten Profile + G2 combos judged on the pad and on the volume; the bar; what the sound did; G2 and G3
alone change the volume again; own profiles back) and `keys-mouse-reach` (v2, 6: for TextEdit, GeForce NOW and
Notepad in Shadow PC, an "open it, press Go" question, then the engine's keys test and "what came through"). The reader prints their lines (P7, K).

**Templates built (P1):** row 19 `hw-light-rewrite`, built, version 2 (with the guard's `lightRewrite` op and the `restore` option
`keepLights`; version 2 has the answers rule above); row 20 `hw-every-control`, built, version 2 (the G5 question's answers). Both are read by `scripts/tools/controller-tests.py` (lines labelled P1).
**Row 21** `hold-check` ("GDHub holds the controller (P3)"), built, version 3 (every outcome answered; typed answers): `underHold`, no controller ops, no lease, the picker refuses it until the hold is on and held (the template-level `requires.hold`, read from the app's mirror of the engine status), 19 steps (the bar 2 min, the six paddle and SAX keys on the echo rule, G2 to G4 on the volume rule, the power cycle, Mac sleep, 10 minutes in full screen, the setting turned off, each with its question; version 2 ends with the plain ask `own-colour-back` instead of the Profile step, because under the hold the app does not read the profile slot), each attempt records the hold's state, lapses and set-ups at the step's start and end (`HoldReadout` gained `lapsesTotal` and `setUpsTotal`), and the reader prints the row-21 summary (lines labelled P3).

- **Test profiles never touch the owner's files for good.** Rows 22–24 ask the engine, over the link, to hold a test
  set for the run. The engine copies the profiles state first and leaves a marker. It puts the state back at the run's end,
  when the run's connection ends, and after a crash at its next start.
  - **Built 2026-12-01 (not installed):** link command `setTestProfiles(on, app)` (additive, a level like `setEditing`, only from the
    installed app); `TestProfileSet` (Test Red, Test Blue with B sent as A, Test White; with a bundle id that app has its own list, Blue
    then White, and every other app Red alone); `EngineProfiles.beginTestSet/endTestSet` (the owner's profiles, active profile and state are
    kept aside, the marker `state/profiles-testset.json` holds a copy of the state, the owner's profiles file and state file are never
    written while the set is held, an edit the owner makes to the profiles file meanwhile is kept for the end, a start with a marker puts
    the state back).
  - **The editing level does not stop a run that holds the set.** Developer mode itself sets the editing level, which would stop every
    switch the rows test; while a set is held `ProfileSwitcher` switches anyway, and at the end it leaves the owner's profile as it was put back.
  - **The templates ask the engine through step ops** `testSet` (with `app`), `testSetEnd` and `postTestInput` (not controller ops: no
    lease, no consent question, nothing to restore, no re-run after the run). A refused `testSet` ends the run; a refused `postTestInput`
    is recorded and its question follows. Row 25's template-level `requires.keys` reads the engine's `keysAllowed` as the app mirrors it.
  - **The app in front is never GDHub.** In row 23 the owner clicks Finder, comes back to GDHub to answer, and the engine still counts
    Finder; the steps say so and ask for an app that is neither Finder nor GDHub for the other list.
- **Back fix first (P1):** a Back past a step that changed the controller restores first and redoes every op up to the
  step landed on (the open item from H5). The reader marks an attempt that ran after such a Back.

## Results

**Row 19, `hw-light-rewrite` version 2, 2026-11-30 09:19** (`dev-runs/2026-11-30T09-19-09_engine_hw-light-rewrite.json`;
complete; `controllerChanged` false; restore ok, read-back mode the controller's own; no in-flight file). The owner went Back
nine times; the Back fix put the controller back each time and the earlier attempts agree with the last ones.

| Step | What the owner saw (last attempt; earlier attempts) | What it means |
|---|---|---|
| Software mode + keep-alive, no colour | "It went off just now" 3.1 s after software mode began (also 1.1 s and 4.2 s) | Without a colour from the app the controller's own colour goes off soon after software mode begins (H3/H4 saw about 16 s) |
| Cyan written once, then nothing for 90 s | no change for 90 s (also "Cyan stayed on the whole time" at 89.5 s and at 33.1 s) | **A colour written once stays.** The 16 s does not apply once the app has sent a colour |
| Amber, written again every 12 s, 60 s | no change (also no change, and "stayed on the whole time" at 4.1 s) | Writing again never made it blink |
| Blue, every 8 s; white, every 4 s | no change for 60 s each | 4 + 8 + 14 writes, none refused |
| Given back, lights handle left open | "A moving rainbow" | Leaving the handle open does not avoid the rainbow |
| Lights closed as well | "Nothing, it is off" | |
| Profile until the start colour | pass | The owner's colour comes back with Profile once round, as before |

**Set on the branch (`HoldParameters`):** the colour is written right after software mode and again every 30 s, as
insurance only (a third of the 90 s seen; row 21 watches the bar for 2 and 10 minutes under it); the give-back closes the
lights handle (no gain from leaving it open). Open: whether the rainbow can be avoided at the give-back at all (today the
owner presses Profile once round); the table (G1–G5 at 1, bytes 0, 15, 24, 25) waits for row 20.

The first row 19 run (08:35, version 1) is not used: its questions had "Now" and one other answer only.

**Row 20, `hw-every-control` version 2, 2026-11-30 17:48** (`dev-runs/2026-11-30T17-48-20_engine_hw-every-control.json`;
complete; `controllerChanged` false; restore ok, read-back mode the controller's own; no in-flight file). Every control
pressed once in the controller's own mode and once in software mode with G1–G5 at 1 (the hold's table).

| What | Own mode | Software mode, G1–G5 at 1 |
|---|---|---|
| D-pad, A B X Y, LB RB, L3 R3, View, Menu, Start, G1–G5 | report 0x06 | the same report 0x06 bits, plus a software event |
| LT, RT | 10-bit values (bytes 9–11) | the same; no software event |
| Paddles, SAX | their own bit (byte 14 bits 3–7, byte 15 bit 0) **and** the echo (hat, A, B) | their own bit only: the echo is gone |
| Profile | (not pressed: it would step the profile) | byte 14 bit 0 and software event 31 (as H4) |
| G5 pressed twice | the bar went off and on, and came back as the moving rainbow (the owner, 18:13 and 18:15: "G5 it to turn off and turn on the whole light bar") | "Nothing happened" |

Software-event bit = key-table index for every control seen: D-pad 1–4, A 5, X 6, Y 7, B 8, LB 9, RB 10, L3 13, R3 14,
**View 16** (H6's bit 16 is View, not the power button), **Menu 17**, **Paddle outer right 18, inner right 19, inner left
20, outer left 21, SAX left 22, SAX right 23, Start 24**, G1–G5 26–30, Profile 31. The nine in bold are added to the
hardware description (`envision-pro-hardware.json`). No control sent bits 0, 15 or 25, and LT and RT (11, 12) send none.
Start's byte is 0 in the owner's table and Start still shows in report 0x06 in software mode, so the "0 removes it from
report 0x06" rule of U5 holds for G2–G4 but not for Start.

**Set on the branch (`HoldParameters`):** the hold's table is G1–G5 at 1 and every other byte as read (bytes 0, 15 and 25
belong to no control). With it every control the hold needs shows in report 0x06 in software mode; the paddles and SAX
need the App path's composing (no echo), as P2 already does. G5 in the controller's own mode turns the whole light bar off
and on (the owner tried it again at 18:15; no eco mode); in software mode it shows nothing, so the hold keeps it at 1 and
the light stays the app's. An idea for later, not in this plan: under the hold the app could give G5 the same job (bar off
and on), from its software event bit 30.

**Row 21, `hold-check` version 3, first run 2026-11-30 19:15** (`dev-runs/2026-11-30T19-15-25_engine_hold-check.json`;
stopped at step 15 by an Esc pressed by accident; Esc no longer stops a run and a stopped run can now be continued). Passed:
the six paddle and SAX keys reach the pad as one item each under the hold (D-pad left, up, down, right, A, B), G2, G3 and G4
change the volume, the hold set up again after the controller was switched off and on and after Mac sleep. **The bar stayed
dark the whole time** (the owner: "It never turned on. Always light bar was off"; after the power cycle "it went Cyan bar
on, and then quickly light went off"; after the wake "No, it is off"). Likely cause: the owner had turned the bar off with G5
in the controller's own mode at 18:15, the controller keeps that, and it hides the app's colour too (rows 16 and 18 after
18:15: the bar off until a Profile press; row 19 at 09:19, before the G5 test, showed the app's colours). To check: the
setting off, G5 once (the bar on), the setting on again. Then row 21 again from the start.

**Row 21, second run 2026-11-30 19:57, complete** (`dev-runs/2026-11-30T19-57-15_engine_hold-check.json`), after the owner
turned the bar on with G5 (setting off, G5, setting on): **the bar stayed lit** for the 2 minutes, through the controller's
power cycle (set up again), after the Mac woke (set up again) and through 10 minutes with another app in full screen; the
paddles, SAX keys and G2–G4 passed again; the setting turned off gave the controller back (the moving rainbow, then the
owner's colour with Profile). The G5 cause is confirmed. **But the bar was cyan, not green** ("always was cyan"): the hold
wrote the screen green #39C16C, whose blue (0x6C) shows as cyan on the LEDs. Fixed: the hold writes pure green (LED values
0, 255, 0; the lowest value 1 for the 0s). Also seen: Mac sleep gives the controller back (cyan to the rainbow) and the wake
sets up again (back to the colour); a controller button did not wake the Mac, the mouse did (macOS, not GDHub). Lapses 2 in
the run, both at expected moments (the power cycle, the setting off). **Pure green checked 2026-12-01:** with the setting
on again the owner saw the whole bar green ("I see whole bar green"); the engine reported the hold held, colour #00FF00,
set-ups 1, lapses 0. Open for P3: days of play.

The first row 20 run (09:47) is not used (LT pulled before Go, the unseen 10 s). In this run LT and RT ran their whole
20 s after a pull before Go (the step's rest was a frame with the trigger part way down); fixed: the back-at-rest check
leaves the trigger values out.

**P7, rows 22–24 (2026-12-01, the first runs on the installed P6 build):**

- **Row 22 `profiles-switch` (15:35): pass.** Every step judged pass and every bar answer as expected: Profile steps Red →
  Blue → White → Red; Profile + G3, G2, G1 jump to White, Blue, Red; Profile + G4 changes nothing (no fourth profile); B
  sends A in Blue. At the end the owner typed "yellow how it shows on app, same on controller" (their own profile, Dune
  Awakening, is yellow).
- **Row 23 `profiles-front-app` (15:39): pass**, one step not judged: B in Red came out "inconclusive: pad state unknown"
  (B in Blue, judged the same way, passed). Finder in front gave Blue; Profile there stepped to White; another app gave
  Red; Finder again gave White (last used there); own colour back.
- **Row 24 `profiles-combo-fast` (15:42): fails.** The owner, typed: "two press at same time togther is to tricky. It was
  volume going up and down, as well prfile colour to bue"; the sound "went down". The combos step was not judged
  ("pad state unknown"); the run recorded 166 consumer (volume) reports during the combos. So G2 changed the volume
  during Profile + G2, which the "Profile held" rule (P5) is there to stop; and the judge could not read the pad twice.
  G2 and G3 alone change the volume again afterwards (pass).
  **Why (read from the recording, 2026-12-01 16:50):** the order of the two presses. In the three attempts the owner
  pressed Profile first 120 times and G2 first 24 times (G2 1–61 ms before Profile, most under 25 ms: "at the same time").
  Replaying `ControllerFrameEdges` on the frames: with Profile first every volume press fell inside the silence (the last
  attempt: 69 of 69); with G2 first none did, because the rule arms the silence only when Profile goes down with no G2–G4
  down, and such a press is no combo at all: G2 reaches the pad and the volume, and Profile's release is a **step**, not
  the jump (the colour the owner saw). The controller's own volume report lags the G2 frame by 12–105 ms, so arming the
  silence when Profile arrives would still miss 10 of the 24 (the report came less than 8 ms after Profile, or before it).
  **Why the pad state was unknown:** the Developer pad reader starts afresh with each run window (15:39:12, 15:42:20); the
  virtual pad answers no GetReport (no "seeded" line), and it reports only on a change. So a step right after the start
  whose right answer is "the pad gets nothing" can never be judged (row 24 combos), and the first press after the start is
  judged from nothing (row 23 B in Red).
  **Fix (P7 fix 1, the owner 2026-12-01 17:03 on the volume: "controller own button volume if button those buttons are not
  assigned"):** G2–G4 keep the controller's own volume while they are at their built-in function (an assigned one is
  already silenced by the mapping's set); GDHub does not send the volume itself.
  - **Either order:** a G key that went down at most 100 ms before Profile (both in software mode) makes the same combo
    as Profile then G: the jump to its place (never a step on Profile's release), the G key hidden from the pad from the
    Profile press until its own release (the pad has seen it for those few ms), and the silence armed unless a G2–G4 is
    down that went down earlier than that. `ControllerFrameEdges.step` takes the frame's time for it; at rest it still
    returns after two integer tests.
  - **The silence lingers 150 ms** after Profile and the G keys are up: the controller's own volume report lags its
    buttons by up to about 105 ms (measured), so a quick combo's press or release would otherwise land after the silence.
  - **Known limit, accepted with the choice:** with G first, the controller's own volume report sometimes comes before
    Profile (10 of the 24 in the run), so such a press can still move the volume one step.
  - **The judge:** when the pad reader has no state at a step's window, the run takes the pad as at rest if the
    receiver frame just before the window opened was at rest (a controller at rest gives a neutral pad under any mapping);
    otherwise it stays "pad state unknown". (Built: a judged step's window opens only while Go is set, and any frame not at
    rest withdraws Go, so for those steps that frame is always at rest.)
  - **Built and installed 2026-12-01 17:23** (engine steady, layout, mapping and profiles unchanged); tests 2329 + 200.
    The owner, asked to run row 24 again (17:46): "I think ot very silly to say. Press together as quick as possible. It never
    will be same sequance, because of use physics. When pres profile and g2 it change colour other wise volume down if is a
    mistake with speed. What is you purpose of test?"; then (17:47) **"I you press and hold Profile, and press g2 it always
    works"**. That is the result for P7: held Profile then G2 switches every time with the volume still (the recording: 120
    of 120). Row 24 `profiles-combo-fast` is retired; `keys-mouse-reach` is picker row 24 from the next install.
- **Row 25 `keys-mouse-reach` v1 (15:56, stopped 16:03 at the "Direct mouse input OFF" step):** TextEdit on the Mac: "All
  of it" (gdhub typed, the pointer moved in a square, a right-click menu). **A GeForce NOW game: "All of it"** too, so the
  engine's posted keys and mouse reach a GFN stream; no driver keyboard is needed for GFN. Shadow PC: not run yet (row 25
  v2, installed 16:16, asks for TextEdit, GeForce NOW and Shadow).

**Keys in a GeForce NOW game (2026-12-01 18:12):** the owner, with Dune Awakening active (SAX left and SAX right send 1):
"Why does it work on Notes but not on GeForce Now? I mean keybinding keyboard 1", then "it does read if I press from my
keyboard". The engine was right (profile Dune Awakening, keysNeeded and keysAllowed true). GeForce NOW's own log
(`~/Library/Application Support/NVIDIA/GeForceNOW/geronimo.log`) says why: each time the game stream took focus (18:11:23,
18:13:06) it logged "Enabling HIDKeyboardManager" and "Enabling HIDRawMouseManager", so in a stream it reads keyboards and
mice from the HID devices themselves, and a key GDHub posts as a macOS event never reaches the game; the owner's real
keyboard does. This confirms output-layer §1's finding. Row 25 v1's "All of it" for GeForce NOW (about 16:00) was not in a
game stream: the log of that time is gone (GFN started a new log at 17:41), and a right-click menu came up, which a game
would not show. **The way on is a keyboard and mouse of GDHub's own driver (driverkit-dext-design D8)**: a device GeForce
NOW reads like a real one (it does not filter out virtual HID keyboards). A driver update: the owner's word first.
The owner on that (18:15): **"we don want to have driver for each app, we want to have driver works with all apps rather
specific"**. D8 fits it: one keyboard and mouse device in GDHub's existing driver, read by every app as a real one (apps
that take macOS events get its presses as events, apps that read devices see it as a device), so the plan for D8 is that
every key and mouse output goes through it, in place of posted events, for all apps alike; nothing per app.

## UI (P6; from the approved mockup)

On the existing screen, the owner's rules: a click on a label or chip opens a plain menu; a mode like Edit layout and
Mapping; hidden, not greyed; the way out at the top.

- **Profile chip** in `ControllerStatusStrip`, where the profile dot is now: `● Racing · GeForce NOW ▾`. Its menu: the
  app in front's profiles, numbered 1…5, with a tick on the current one; "New profile…" (name and folder), "Rename
  "<name>"…", "Colour ▸", "Delete "<name>"…" (hidden when it is the only one; asks first, a copy stays in the backups);
  "Edit profiles…" (the owner, 2026-12-01: "we do have edit profile but I don't see there to add new or delete profile").
- **Folders** (the owner, 2026-12-01: "allow to organise profiles with Folder and subfolder structure"; on v7: "This list
  will get very long once you have plenty of games and apps. We need a left panel for Folder, with a subfolder, maybe."):
  Profiles mode is two panels: on the left a search field, "Any other app", and the tree of folders and subfolders (any
  depth, with counts), which hold games/apps and profiles alike; on the right what is in the selected folder (its games
  with their numbered profile chips and "+", then its unused profiles); search covers every folder. On a narrow window the
  panels stack. The chip's menu stays short: the app in front's profiles, "Other profiles ▸" following the folders, then
  the profile actions. The tree of folders and subfolders (any depth) holds the profiles; a folder's menu: New subfolder…, New
  profile here…, Rename…, Move to ▸, Delete folder… (its contents move up; no profile is deleted with a folder); a
  profile's menu adds Move to folder ▸ and Add to app ▸; drag and drop moves too. Picking a profile for an app follows
  the folders in sideways menus. The file gains `folders` (`{id, name, parent}`), and each profile and each app entry an optional
  `folder` id, both additive (an older file reads as all at the top level); the engine ignores folders. **Model built 2026-12-01** (the
  screens later): `ProfilesFile.createFolder/renameFolder/moveFolder/deleteFolder/moveProfile/moveApp` and `children(of:)`; an unknown folder id reads as
  the top level, a loop is broken, a folder cannot go into its own subfolder, deleting a folder moves its contents up and deletes nothing.
- **Profiles mode:**
  - In the toolbar, beside Edit layout and Mapping; a `ModeGate` mode, shown when the setting is on, so profiles can be
    edited while the controller is off.
  - One row per app (the apps with their own list, then "Any other app"). Each row is a sideways-scrolling row of
    profile chips (number, colour dot, name) and "+".
  - A chip's menu: Rename, Colour ▸ (swatches), Edit mapping (opens Mapping mode on that profile), G2–G4 change the volume
    ✓, Move left / right, Remove from this app, Delete. Each is hidden where it cannot apply.
  - "+ Add app" lists the running apps. "Done" is at the top.
- **Mapping mode** edits the profile shown on the chip.
- **Controller menu:** "Let GDHub run the controller" ✓, the profile list, "Turn off after ▸", and "Give the controller back its
  own settings".
- **Rarely used things move to a Developer menu** (the owner, 2026-12-01: "Re-learn, developed mode, edit layout, sleep
  after should be in place where rarely need to be accessed. We need to add Developer next to Controller and move to
  Developer"; "From the GitHub menu add the Developer which will unhide Developer, Driver, Layout"):
  - GDHub (app menu) ▸ "Developer" ✓, off at first: while off the menu bar is GDHub, Edit, Controller, Window, Help; on, it
    shows Controller, Developer, Driver, Layout.
  - The Developer menu: Developer mode, Edit layout, Learn all (guided), Re-learn a control… (a small mode: click the
    control).
  - Gone from where they were: Re-learn from each control's menu; Edit layout, Learn all and Developer from the toolbar;
    the Sleep after picker from the status strip.
  - **The Controller menu keeps the turn-off timer** as "Turn off after ▸" (Off, 5, 10, 15, 30, 60 min; the row shows the
    current value) (the owner, 2026-12-01: "In Controller I would add Timer when the controller turns off", "I mean
    Controller menu next to developer").
  - **Developer things show only while GDHub ▸ Developer is ticked**, hidden (not greyed) otherwise (the owner: "Any
    developer stuff must be visible in developer mode"): the Developer, Driver and Layout menus; the input monitor and its
    button; the label check line; every driver or engine wording ("App drives", "Driven by", driver build notes) in menus,
    footnotes and hint lines.
- The bar and the other profile lights on the picture show the profile's colour.

## Safety rules (they hold in every phase)

1. Nothing is written to the controller until the owner turns "Let GDHub run the controller" on (or says yes in a
   Developer run). Every write has its restore: mode 1 and the table exactly as first read; the hold adopts no table but
   that copy and its own.
2. One sender to the controller (the move plan's rule 1): after the move, only the engine.
3. The owner's mapping is never lost:
   - migration keeps its own copy;
   - edits keep backups;
   - a switch writes no file;
   - tests use their own folder;
   - test profiles are put back after a run and after a crash.
4. Before every install, the layout, mapping and profiles files are copied and compared after the relaunch.
5. No driver change, no `Dext/` or `Shared/` edit; no disassembly; no sudo. The engine's isolation rules stay. (K's
   driver keyboard and mouse, D8, only on the owner's word after row 25.)
6. One holder of the controller at a time; the hold gives way to every Developer run except those built to run under it.
7. Every hands-on check is a saved template (rows 19–24), run from the picker, named by number and title.

## Risks

- **The move comes first** and is the largest part (its own plan).
- **The light timer and flash wear:** writes every few seconds for hours, inferred to be RAM. If row 19 shows the light
  needs a write more often than every 4 s, the plan stops for the owner.
- **The App path drives the pad while the hold is on.** It passed rows 1–7 and T8's latency checks; the driver takes over
  again when the hold ends.
- **G5 may toggle eco mode at 1 in software mode.** If row 20 shows it, G5 stays at 0. It then reaches only the engine:
  combos still work, the pad never sees it.
- **The front app from the engine** may need the second agent or the app (P4 measures; the owner decides if only the app
  works).
- **A front app that streams several games** (GeForce NOW, Shadow, also Wine, CrossOver and Parallels): the Mac cannot tell
  the games apart. The owner picks with Profile or Profile + G1…G5.
- **The rainbow after a give-back** and the swallowed first Profile press (H2, H4, H6): each time the hold ends, and so
  on every install.

## Questions for the owner

Open: **D8, a keyboard and mouse of GDHub's own driver**, so keys and the mouse reach a GeForce NOW game (it reads only devices in a stream; 2026-12-01 18:12). Planned in docs/plans/driver-keyboard-mouse-plan.md (v2); the owner approved it 2026-12-01 18:34 ("Approve"). **Done for GeForce NOW**: driver 25 installed 19:41; the owner, 19:49, SAX left → 1 in Notes and in a GeForce NOW game: "Works in both".

## Answers

The owner, 2026-11-29 (question dialog, after plan v2 and mockup v1 were sent):

1. Where GDHub holds the controller: **"In the background engine"** (v2 had proposed the app; v3 and v4 are built
   around this, and the move became its own plan).
2. The app drives the pad while held: **"Yes, app drives"**.
3. An app without its own profiles: **"Default"**.
4. Switching to an app with several profiles: **"Last used there"**.

2026-11-30 00:37, after both plans and mockup v1b were sent for approval: **"Apprall"** (approve all; work through the phases, stop only where the owner's hands are needed).

2026-12-01 10:20, after the bar showed green under the hold: **"Why don't we make profiles, ability to assign keyboard
buttons or mouse? After this I will test for couple days and we fix dring gameplay"** (v5: phase K added; the days of play
move into P7).

2026-12-01 11:51, after mockup `docs/mockups/keyboard-mouse.html` v8 (v1–v7 reviewed the same morning: submenus, the
on-screen keyboard, sideways submenus, the Developer menu and GDHub ▸ Developer, the chip's profile actions, folders, the
turn-off timer in the Controller menu, developer things hidden, symbols on the labels with tooltips, G1–G5 symbol only,
mouse drawings, the left folder panel): **"OK"**. P6 builds from v8.

2026-12-01 15:19, on a screenshot of the status strip's line "Keys and mouse need your OK: System Settings → Privacy &
Security → Accessibility → GDHub on.": **"this text is wrong. Follow 27 update"**. macOS 27 calls the list Device Control
and Data Access; the strip, the Mapping menu, the key window, row 25's Start block and notes, and the engine's refusal now
name it by the running macOS.

2026-12-01 16:02, on row 25 v1's step "Open a text box in a GeForce NOW game, with Direct mouse input OFF": **"did you
actually check is is exisit Direct mouse input off?"** It had not been checked: the setting came from output-layer §1's
reading of NVIDIA a_id 4868. GeForce NOW 2.0.90 for the Mac has no such setting (K, "Where it may not reach"); row 25 v2
asks for GeForce NOW once.

2026-12-01 16:06, on the developer line "Driven by: App (mapping needs a driver update: SAX left sends 1: keys and mouse
are sent by GDHub, not the driver)": **"this message as well is confusing. make it clear what I need to do"**. A key or
mouse pick needs no driver update; the line now says "Driven by: App (normal: SAX left sends 1, and keys and the mouse
always come from GDHub). Nothing to do." and every other reason ends "It works as it is; only a later driver update could
take this over. Nothing to do." (`InputPathMenu.appDrives(because:)`, the Driver menu and the line next to Mapping).

2026-12-01 17:48, after testing a key in Notes with the Dune Awakening profile: **"I have Dune Awakening profile and I
tested on Notes, it doesn't work. It suppose to imitate keybard press"**. Two causes, neither in the key path (keysAllowed
true): the retired row 24's run from 17:42 was still open, so the engine's test set (Test Blue) stood in for the owner's
profiles; and the active profile was Default, not Dune Awakening, because every install restarts the engine and a start
enters "any other app" on its first profile. Asked whether a pick should outlast a restart: **"No, start on Default"**
(18:01). So a restart keeps starting on the first profile of the front app's list (answer 3 stands); a profile for a game
comes on by itself only when the game's app is added to it.

2026-12-02 18:56: **"When I turn the controller off and back on, it always resets to default profile. Why? It suppsoe to
remember last state if app is not assigned"**. What the log shows: the engine ran on through the power-cycle (same process
since 2026-12-01 21:57) and no profile switch was made at 18:53 (off) or 18:53:48 (on); Default had been active since at
least 15:31. The cause found: at 15:30:12 the app made "WoW", said it was in use, and the engine refused it ("profile not
switched: no such profile"), because its file watcher had not read the new file yet. Earlier power-cycles are no longer in
the log. Built:
- **Unassigned apps remember** the profile last used in any of them (`ProfilesState.lastOther`), also after a game with its
  own list and after the engine restarts. This takes the place of answer 3 ("Default") and of "No, start on Default"
  (2026-12-01 18:01), which the new words go against; the owner is told so and can have Default after restarts back.
- **A profile just made is found**: the engine reads the profiles file once more before it says "no such profile".
Installed 2026-12-02 19:04 (app-only, driver 25; engine steady, data unchanged). Checked live: WoW active before the install and
still active after the engine's restart. A power-cycle after the install is the owner's to check.
2026-12-02 23:55, asked whether to move the keys set at 15:31 (meant for WoW, saved in Default): **"Yes, move them"**. SAX left
M, SAX right C and G1 B moved from Default to WoW (backup kept; nothing else in the file changed); the engine and the app
both show them.
The owner's check with the controller on again (the profile stays WoW, the bar blue, M, C and B in WoW), 23:56: **"all good"**.

## Not in this plan

- Per-game detection inside GeForce NOW, Shadow or Wine.
- Macros, turbo, layers, long and double presses (output-layer P4).
- Lights other than the bar (U1: indexes 1–8 show nothing).
- Effects or animation.
- Onboard profile writes; U7.
- The driver update that would let the driver drive under the hold (remap step 2, S5–S7).
- The engine-agent plan's E3 (one engine core for in-app mode).

## Review (v1 → v2)

An independent read-only review of v1 against the code (2026-11-29): 16 findings, 1 blocker, 9 major, 6 minor. Two were
spot-checked here before folding in:
- App Nap: `PadActivity` holds its opt-out only while the window's own pad is published (`DriverManager.swift:423–431`).
- The centre power button is Start, button 11, in `docs/protocol/envision-pro-receiver.md`, so H6's bit 16 is not known
  to be "power".

| # | Severity | Finding | Where it went (v4) |
|---|---|---|---|
| 1 | blocker | The keep-alive and light timers run on the main queue; App Nap in engine mode; a lapse is noticed only at off/on | The hold is in the engine (`ProcessType` Interactive, no RunningBoard); P2's lapses; row 21's 10-minute full-screen step |
| 2 | major | A profile held the whole `ControlMapping`, so learned bindings would be lost on a switch | P4: outputs only, bindings shared, one composer |
| 3 | major | Migration "unchanged" contradicted explicit paddle outputs; `.builtIn` stays selectable | P2: `.builtIn` composed into the echo item under the hold; stored mappings unchanged |
| 4 | major | The volume switch-off is slow, has no API, can leave a key stuck, and would act in own mode | P5: the temporary set, its rules, only with the mode bit; row 24; the fallback |
| 5 | major | `begin` refuses under any lease; rows 1–12 take no lease | P2: "Developer runs", `underHold` |
| 6 | major | Test profiles would overwrite the owner's mapping file | Templates: the engine holds a test set, copies and puts back; safety rule 3 |
| 7 | major | Bytes 0, 15, 24, 25 also 0; View, Menu, Start, paddles, SAX unnamed; bit 16 unclear | Row 20; set-up step 3 |
| 8 | major | Switch writes would push the backups out; `active` in the profiles file | P4: a switch writes no file; state apart; backups on edits only; migration copy apart |
| 9 | major | Two writers of the mapping file; switches during edits | P4/P5: no write on a switch; edits split; switches wait while editing |
| 10 | major | The lease clears its copy on every unasked restore; re-reading may adopt a changed table; the write is unchecked | P2: set-up steps 1 and 3; which reasons set up again |
| 11 | major | Other copies, display-only, in-app mode, the in-flight file | The move plan ("Where things run", C3) |
| 12 | minor | The echo filter keeps hiding in software mode | P2: skipped per frame while bit 0x02 is set |
| 13 | minor | The sleep timer is refused while held | P2: written inside the hold |
| 14 | minor | The rewrite contradicts "never on a timer"; does a write restart the 16 s; busy flag | Row 19's first step; P2's light |
| 15 | minor | The rainbow after every give-back; "once round" may miss | Row 19's give-back step; P2's give-back note |
| 16 | minor | Onboard slot reads, the front app at launch, matching by path, Wine/Parallels, `ModeGate`, Profiles shown by the setting, login opens hidden, scope | P2, P4, P5, UI; parts with a stop after each |

## Review (v3 → v4)

An independent read-only review of v3 against the code (2026-11-29): 16 findings, 2 blockers, 9 major, 5 minor. Three
were spot-checked here before folding in:
- `MapBlobEncoder.limit` returns nil for empty `outputs` (`MapBlobEncoder.swift:173–174`).
- `scripts/engine-agent.sh`'s `bootout_wait` kills with `-9` after 6 s.
- `EngineAgentTests` does not pin `ExitTimeOut`.

| # | Severity | Finding | Where it went |
|---|---|---|---|
| 1 | blocker | Paddles on `.builtIn` stay dead under the hold: the all-`.builtIn` mapping fits GDHM v1, so the driver keeps driving; a per-frame rule would need `Shared/` | P2: the echo keys composed into `.pad(echoItem)`, `limit` refuses, stand-down, Swift mapper; `invalidateMapping` on hold on/off |
| 2 | blocker | Setting up again rejects the hold's own key table after a lapse or a wake | P2: set-up step 1 accepts the copy or the hold's last table |
| 3 | major | C1 is a concurrency rewrite | The move plan, C1 |
| 4 | major | E2's timeouts and queue do not fit controller commands | The move plan, C2 |
| 5 | major | Leases not tied to a connection; engine respawn | The move plan, C2; P2's set-up counter |
| 6 | major | Bootout kills after 6 s; `ExitTimeOut` not pinned; queue name clash | The move plan, C1 and C3; P2: every install gives back |
| 7 | major | "A lost hold is safe" overstates it (dark bar, rainbow, eco) | "What the tests already settled": reworded |
| 8 | major | Fast user switching has no mechanism | The move plan, C3 (the console user's engine only); P2 ends the hold on switch-out |
| 9 | major | The mapping file's meaning after switching: `didSet` saves, the watcher bypasses a composer, `requires.mapping`, the put-back | P4: one composer in both processes, adopt without saving, edits split; templates: the engine holds and puts back the test set |
| 10 | major | Developer inputs that move: slot readings, after-release read, `tMs` origin | The move plan, C2 |
| 11 | major (scope) | The move should be its own plan | `controller-in-engine-plan.md` |
| 12 | minor | `CGWindowListCopyWindowInfo` and isolation; the front window is not always the active app; a second agent | P4: three sources, measured with Game Mode on |
| 13 | minor | The isolation scan's list | The move plan, C1 |
| 14 | minor | Enforcing one sender; the app's 0x01 handling | The move plan, C3 |
| 15 | minor | Set-up triggers (interface 4 after `.active`); the lapse detector; Input Monitoring | P2: "on" = active and interface 4; lapses counted after 0x02 seen; the move plan, C2 |
| 16 | minor | Two in-flight paths; the rename's timing | The move plan, C3 and Risks |
