# Controller tests: can the app drive the lights and take keys from the controller?

Status: plan v2 (2026-11-29), approved by the owner ("Approve, build K1"). v1 had an independent read-only review against the code: 21 findings (2 blockers, 10
major, 9 minor), all checked against the code and folded in below; "Review (v2)" at the end says where each went. The owner
asked for it: "Yes, plan the tests". Background, sources and the questions U1–U7:
`docs/research/controller-hardware-vs-app.md`.

Goal: answer U1–U6 on the owner's controller with six re-runnable Developer-mode templates (H1–H6), without leaving the
controller changed. U7 (setting the profile slot 0x6E) and writing onboard profiles are not in this plan.

## Phases

| # | Phase | Title | Exit | Status |
|---|---|---|---|---|
| 1 | K0 | Plan, independent review folded in | Review findings folded in; owner's OK on the plan | ✅ done 2026-11-29 (v2: 21 review findings folded in; owner: "Approve, build K1") |
| 2 | K1 | Channel: hardware description, handle commands, the takeover guard | Tests green with a fake channel: every op's bytes, the converging restore from every state, Cmd-Q, launch, power cycle, other copies | ✅ done 2026-11-29 (1534 Swift + 132 Python tests; 92 new; not installed, nothing sent to the controller; see "K1 result") |
| 3 | K2 | Developer mode: controller ops, the consent rule, ask and power steps, new recordings | Tests green; `developer-mode-files.md` updated; Python readers green | ✅ done 2026-11-29 (1597 Swift + 141 Python tests; 63 + 9 new; not installed, nothing sent to the controller; see "K2 result") |
| 4 | K3 | Templates H1–H6, reader script, install; owner runs H1 (read only) | Installed app-only; H1 report read; layout and mapping equal to their copies | ✅ done 2026-11-29 (installed 13:53 on driver 24; H1 run 13:58, see "H1 result"; fixes after the first runs in "K3 fixes") |
| 5 | K4 | Owner runs H2 and H3 (lights, software mode) | U1, U2, U3 answered in "Results" | ✅ done 2026-11-29 16:09 ("H2 result", "H3 result"; open: how often a colour must be rewritten in software mode) |
| 6 | K5 | Owner runs H4, H5, H6 (keys) | U4, U5, U6 answered; the controller's own settings back (read-back equal) | ✅ done 2026-11-29 22:05 ("H4 result, version 2", "H5 result", "H6 result"; the guard's power-step fix in "H6 first run") |
| 7 | K6 | Results and direction | Research doc updated; the owner chooses the next feature; HANDOFF | ▶ current: research doc and HANDOFF updated; the owner's choice next |

App-only installs (`scripts/build-xcode.sh --no-open --release --same-build`); driver build 24, `Dext/`, `Shared/` and
project.yml's driver block untouched. Before every install: copy the layout and mapping files to `~/GDHub-rollback/`,
compare after the relaunch. Tests never touch the real data folder (`GDHUB_SUPPORT_DIR`).

## Safety rules (they hold in every phase)

1. **Named operations only.** A template asks for an operation by name (K2); the bytes come from the device's hardware
   description, never from the template, so a template cannot send raw bytes.
2. **Never written:** brightness (0x02), the profile slot (0x6E), onboard profiles, the sleep timer (it keeps its own
   path), rumble strength, dead zones, curves. The key table is only ever written as the copy that was read, with the named keys' bytes
   changed (rule 4; byte 0 is the controller's own, 0 on the owner's).
3. **The owner says yes in the app, once per run, before any write.** A template with a write op must have, before its
   first write, an ask step with `consent: true` ("This test puts the controller in software mode and lights its LEDs one
   by one. Everything is put back at the end." · Go on · Stop). Only "Go on" sets the run's consent flag; the core refuses
   every write op without it. Stop, Esc, Skip (→) on that ask, or the run ending there, end the run with nothing written.
   A skipped step never runs its ops. The per-chip re-run and "Re-run failed" are hidden for templates with controller ops
   (hidden, not greyed). Back (←) is offered (changed after the owner's first runs): the step it lands on does its ops again,
   consent already given stays given, ops in flight make Back wait (it is ignored), Back never goes before a step whose
   `restore` ran. Validation refuses a template (built-in or local) whose first write op is not
   preceded by a consent ask. A template with controller ops cannot start while any of its steps has an unmet
   `requires.mapping` (the bar names it, as today's all-skipped rule does).
4. **The key-table copy.** The first `readKeyTable` of a run sets the run's copy; later reads are recorded, never
   adopted. A read is accepted only if it has the table's length and every byte is 0 or 1 (no byte is demanded to hold a
   value: the owner's table has byte 0 = 0). A reading that is not accepted leaves **no copy and no fallback**: `keysToApp`
   and `keysToController` are then refused ("the key table could not be read, so nothing is handed over") and the table is
   never written, so there is nothing to put back. `keysToApp` / `keysToController` change the copy's bytes for the named
   keys only; the restore writes the copy back only when it was a real reading.
5. **One converging restore, used everywhere.** In order: read the mode and (if this run wrote the key table) the table;
   enter software mode if a write is needed; write the copy back only if this run wrote the table and the read differs;
   close only the handles this run opened (a non-zero reply to a close is noted, not fatal); set hardware mode; read back
   (mode 1; the table equal to the copy where it can be read). It works from any state: the controller already back in
   hardware mode, a handle gone after a power cycle, a run that wrote nothing to the table (H2 never writes it).
   Triggered by a `restore` op, the end of the run (complete, Stop, error), Cmd-Q, the controller switching off and on
   outside a power step, the Mac going to sleep, the next launch after a crash, and the Controller-menu item (rule 8). Any
   restore before the template's own `restore` op ends the run (incomplete); a run is never resumed after one.
6. **Cmd-Q waits for the restore.** An application delegate (`NSApplicationDelegateAdaptor`) answers
   `applicationShouldTerminate` with `.terminateLater` while the controller is changed, runs the restore with a 3 s
   deadline, then lets the app quit. If the deadline passes, the in-flight file stays for the next launch.
7. **The in-flight file** `dev-runs/.controller-inflight` (`{pid, processStart, keyTableCopy, keyTableWritten,
   softwareMode, opened}`) exists only while the controller is changed. On launch it is handled as the input-path marker
   is (`DevInputPathControl`): left alone while its process is alive; otherwise the restore runs once the controller is
   active **on the linked identity's control interface** (0x3A08, not the idle 0x3A09 one), and the file is deleted on a
   good read-back. Every GDHub copy that sees a file of a live process treats the controller as changed: it pauses its
   periodic reads and hides its sleep control, so two copies never talk to the controller at once.
8. **A way back by hand:** Controller menu → "Give the controller back its own settings" runs the restore. Shown only
   while the controller is changed or the in-flight file exists (hidden, not greyed).
9. **No sleep-timer change while the controller is changed.** The sleep control is hidden in the Controller menu and in
   the status strip, and `runApply` itself refuses (an apply queued before the takeover cannot slip through).
10. **If the restore cannot be confirmed** (no reply, read-back differs): the result says so in plain words, the in-flight
    file and the menu item stay, the next active controller retries. Last resort, written in the result: switch the
    controller off and on (the colours are not stored, OpenLinkHub issue #519); for the key table, iCUE on the owner's
    Windows PC.

## K1: channel

### The hardware description (data, not code)

A new bundled, read-only `Resources/envision-pro-hardware.json`, like the lights description; numbers are decimal, as
there. Another device gets its own file; no SCUF ids in feature code.

```
{
  "targets": { "controller": 9, "receiver": 8 },
  "mode": { "property": 3, "hardware": 1, "software": 2 },
  "heartbeat": { "command": 18, "targets": [8, 9], "intervalSeconds": 10 },
  "lighting": { "resource": 1, "handle": 0, "leds": 9, "format": "planarRGB", "minValue": 1 },
  "keyTable": { "resource": 2, "handle": 1, "length": 32, "keep": 1, "toApp": 0, "fixed": { "0": 1 },
                "keys": { "dpad_up": 1, "dpad_down": 2, "dpad_left": 3, "dpad_right": 4, "a": 5, "x": 6, "y": 7,
                          "b": 8, "lb": 9, "rb": 10, "lt": 11, "rt": 12, "l3": 13, "r3": 14,
                          "g1": 26, "g2": 27, "g3": 28, "g4": 29, "g5": 30, "profile": 31 } }
}
```

Keys use the layout's control ids (all exist). Paddles and SAX (bytes 18–23) are left out until a test ties each byte to
a physical key; Lock, Menu and Power (16, 17, 24) too. The lights description gains `"onDevice": false` on the Mute
light (default true): lights the controller really has are the ones `onDevice`.

### Handle commands (`BragiPacket`)

- Open `0D <h> <res>`, always as close-then-open (`05 01 <h>` first, its reply noted), since a handle left open by a
  crashed run would refuse the open.
- Write `06 <h> <len LE32> <data>` (27 or 32 bytes: one frame).
- Read sequence for the key table: open `0D 01 02`, probe `09 01` (reply recorded), read `08 01` (data from offset 4),
  close `05 01 01`. The raw replies are kept in the attempt; acceptance is rule 4.
- Heartbeat `12` to each target in the description; an unanswered heartbeat is logged, never a failure (a reply from the
  controller has never been captured).
- `Reply` keeps the whole payload, not 4 bytes. Handle ops get their own timeout (2 s) and drain (1 s), so a slow flash
  write's late reply is not credited to the next request.
- Unit tests pin every frame byte for byte against the research table.

### The takeover guard (`ControllerTakeover`, in the control channel's serial queue)

One owner (a Developer run) at a time. Operations: `softwareMode`, `heartbeat(on|off)`, `lights(colours[9])`,
`keysToApp([ids])`, `readKeyTable`, `readMode`, `readProfile` (the lights description's read target and property),
`restore`. Each goes through the existing serial queue, between the 60 s battery and profile reads; `quiet` pauses those
reads (H3). After `softwareMode` the heartbeat is on unless a later op turns it off. Heartbeats do not flip `isBusy` (no
spinner flicker every 10 s).

Whether the controller answers GETs in software mode is not known on wireless (only a wired log shows it; the sleep path
reads after it has restored hardware mode); H2 checks it with `readMode` and nothing in the guard depends on it.

Tests (fake channel): the bytes of each op; the restore from each state (hardware mode already, handle gone, table
unread, table not written, read-back mismatch); Cmd-Q with a reply and with a deadline miss; launch with a file of a dead
process (restores) and of a live one (left alone, this copy goes quiet); power cycle outside a power step (restore, run
ends); the 0x3A09 interface ignored for the restore; `runApply` refused while changed; no second owner; nothing sent while
the controller is not active.

## K2: Developer mode

The core (`DevRunCore`) stays pure: new `Action.controllerOps([op])` and `Action.restoreController`, new
`Event.controllerOpResult` and `Event.restoreResult`, a new phase `.controller` while ops are in flight. `DevSession`
gets the control channel the way it gets the driver (`envision.driverForDeveloper`), and carries the actions out.

1. **`controller` on any step:** an ordered list of ops done at the step's start, before its ready phase:
   `{"op": "softwareMode"}`; `{"op": "lights", "led": 3, "color": "#ffffff", "others": "#000000"}`;
   `{"op": "lights", "all": "#ff00ff"}`; `{"op": "keysToApp", "controls": ["profile"]}`; `{"op": "heartbeat", "on":
   false}`; `{"op": "quiet", "on": true}`; `{"op": "readKeyTable"}`; `{"op": "readMode"}`; `{"op": "readProfile"}`;
   `{"op": "restore"}`. Any op may carry `"expectRefusal": true` (the status is recorded and the step goes on).
   Validation: unknown op, a control not in the key table, `led` outside 0…leds-1, a colour that is not `#rrggbb`,
   `lights` or `keysToApp` before a `softwareMode` in the run (unless `expectRefusal`), and rule 3's consent order. Colours
   below `minValue` are raised to it. Each op is recorded as `controller: [{op, hex, status, tMs, value?, raw?}]`.
   A refused or unanswered write without `expectRefusal` ends the step `fail` ("the controller did not accept: lights
   (status 9)") and the run (rule 5). Stop during an op lets it finish, then restores.
2. **Kind `ask`:** no controls, no capture window. `title` is the question; `expect.choices` the answers, or `"choices":
   "lights"` = the names of the lights that are `onDevice`, plus "Nothing lit", "More than one", "Somewhere else". One
   button per answer in the Developer bar (existing style, no key shortcuts; no text field). `consent: true` makes it the
   consent ask (rule 3). Optional `seconds` (1…600, its own limit; the 120 s step limit stays for the other kinds): a
   timed question ("Press when the lights stop being magenta") that records the click time or "no change in N s".
   Verdict `recorded`; the attempt stores `answer`, `answeredMs`. `{profileStart}` and `{profileCycle}` are filled in ask
   steps too.
3. **Kind `power`:** no controls; "Switch the controller off, then on". Ends when the run has seen the controller go
   inactive and then active again on the linked identity, 120 s at most. It is exempt from the controller-off pause and
   the ready gate's "frames flowing" check, and while it runs the guard's restore-on-power-cycle is suspended, with no
   restore left queued when it ends (so the test sees what survived).
4. **Recordings** on every step that records the receiver (`record` steps, `recordReceiver` templates): the 0x06 frames
   as today, plus `softwareEvents` (input reports 0x03 from the control interface, `{t, hex}`; today they are only
   logged) and `consumer` (the 0x11 reports, which today are kept only on steps with `expect.volume`; the tap now also
   starts for templates that record the receiver), and the profile slot readings.
5. **Report:** the report is written after the restore result arrives (or its deadline passes), not before it; header
   gains `controllerChanged: Bool` (at the end) and `restore: {ok, readBack, note}`; schema stays 1 (optional keys
   only). Start stays hidden while a restore is in flight. `scripts/tools/controller-tests.py <run.json>` prints the
   answers per question (U1–U6).
6. **Docs:** `developer-mode-files.md` (ops, consent, ask, power, recordings, report keys; "Developer mode never asks
   the controller" is no longer true), the comment at `EnvisionProDevice.swift:178-180`.

## K3: the templates (picker rows 13–18, appended so rows 1–12 keep their numbers)

Every one has `notes`, no `paths` (the input path does not matter here) and `recordReceiver: true`. "Record X n times"
is a `record` step on that control with `rises` n. Each template reads the table itself, so none depends on an earlier
report file.

| Row | Id | Title | Steps |
|---|---|---|---|
| 13 | `hw-read` | Controller settings: read only (H1) | `readMode`; `readKeyTable` (hardware mode; a refusal is the answer, recorded: no fallback to software mode); a closing `rest` |
| 14 | `hw-lights` | Controller lights: which LED is which (H2) | consent ask; `lights` LED 0 white with `expectRefusal` (hardware mode) + ask "Did any light change?"; `softwareMode`, `readMode` (does it answer, and with 2?); for LED 0…8: `lights` that LED white, others dark + ask "Which light is lit?" (`lights` choices); `lights all #ff00ff` + ask "Are all lights magenta?"; `restore` + ask "Is the light back to {profileStart}?" |
| 15 | `hw-software-mode` | Controller software mode: how long it lasts (H3) | consent ask; record A twice and Paddle outer right twice (hardware mode: the baseline); `softwareMode`, `lights all #ff00ff`, `heartbeat off`, `quiet on`; timed ask (600 s) "Press when the lights stop being magenta"; `readMode`; `quiet off`; `softwareMode`, `lights all #ff00ff`, `heartbeat on`; timed ask (180 s) "Press if the lights stop being magenta"; record A twice and Paddle outer right twice (software mode); `restore` |
| 16 | `hw-profile-to-app` | Controller keys: Profile handed to the app (H4, version 2) | consent ask; `readKeyTable`; record Profile once (`own-mode-press`, hardware mode: the slot steps); ask "What did the light do on that press?" with `readProfile` (`own-mode-light`); `softwareMode`; record Profile once (`software-press`, software mode alone, table untouched: the control) + the same ask (`software-light`); `keysToApp ["profile"]`; record Profile once (`handed-press`: the press arrives only as a software event, and the step moves on by itself after 10 s if nothing arrives) + the same ask (`handed-light`); `restore`; the Full check's `profileBack` step (Profile steps the colour again, back to the start). The answers of every light ask: "Changed colour", "Nothing happened", "Went off", "A moving rainbow", "Something else", "Not sure" |
| 17 | `hw-gkeys-to-app` | Controller keys: G2, G3, G4 set the other way (H5; version 2: `keysToController`, since they are already 0 on the owner's controller) | every step `requires.mapping` g2/g3/g4 `built_in` (Start blocked if unmet); consent ask (Mac volume about half, not muted); record G4 twice (hardware mode: mute on, off, 0x11 seen); `softwareMode`; record G4 twice (the control); `readKeyTable`, `keysToApp ["g2","g3","g4"]`; record G2 twice, G3 twice, G4 twice; ask "Did the Mac's volume or mute change on these presses?"; `restore`; G4 twice, digital, `expect.volume: "changes"` (works again) |
| 18 | `hw-after-power-off` | Controller keys: after switching off (H6, version 2) | consent ask; `readKeyTable`; `softwareMode`, `keysToApp ["profile"]`; power step "Switch the controller off, then on"; `readMode`; `readKeyTable` (recorded, not adopted); record Profile once (it moves on by itself after 10 s if no press reaches the app, since after switching on it is not known whether it shows anywhere) + `readProfile`; ask "What did the light do on that press?" with the same six answers as row 16; `restore`; `profileBack` |

What each control step rules out: H3's first record is the input before software mode; H4's and H5's software-mode
steps show what software mode alone does before a key is handed over, so a change at the next step belongs to the key
table. H4 judges on the slot readings (`readProfile` right after each press), not on the colour, because the colour in
software mode is U2's question; the ask is a second witness.

Order for the owner: H1 first (it shows whether the table can be read); H2 and H3; then H4, H5, H6.

## K4–K5: owner runs

The owner picks the row, presses Start, answers the questions. After each run: read the report with
`controller-tests.py`, write the result below, check `controllerChanged: false` and the read-back. A run that ends with
the controller still changed stops the series until the restore is confirmed.

## K6: results and direction

"Results" below, the research doc's U table with answers, HANDOFF. Then the owner chooses: app profiles per game on the
Profile button (needs U4), real lights driven by the app (U1, U2, U3), Mac functions on G2–G4 at the controller (U5),
lights sharing a button's zone (U1).

## Not in this plan

U7 (SET 0x6E), onboard profile writes, brightness, the receiver's own LED, paddles and SAX in the key table, effects or
animation, keeping the controller in software mode while the app runs (the feature after K6, if U2/U3 allow), a text
answer in ask steps (the owner says it in chat).

## Results

### K1 result (2026-11-29)

Built and unit-tested only (fake channel); not installed, nothing sent to the controller.

- `Resources/envision-pro-hardware.json` and `HardwareDescription` (tolerant; a bad section is left out and named, and
  every op that needs it is refused). The lights description has `onDevice` (false on the Mute light).
- `BragiPacket` handle frames (open, close, write, probe, read, heartbeat), pinned byte for byte; `Reply.payload` keeps
  everything after the status. Handle commands wait 2 s and drain 1 s; GET and SET keep 0.6 s and 0.3 s.
- `ControllerTakeover` / `ControllerLease` (one owner, consent for `softwareMode`, `lights`, `keysToApp`; reads and the
  restore need none), the converging restore, the in-flight file `dev-runs/.controller-inflight` (one extra optional key,
  `keyTableCopyRead`), restore on power cycle (suspendable for the power step, nothing left queued), Mac sleep and wake,
  launch (a dead process's file is taken over; a live one's leaves this copy quiet: no periodic reads, no sleep apply, the
  sleep controls hidden), Cmd-Q (`GDHubAppDelegate` + `ControllerTerminationGate`, 3 s; HID callbacks run in the common
  run-loop modes, so replies arrive while the quit waits), and the Controller-menu item `controller.giveBack`.
- The takeover's frames go only to the linked identity's control interface (`HIDMonitor.controlDevice(productId:only:)`;
  `control.send` prefers it); `runApply` refuses while the controller is changed.
- Choices made in the build: the menu item stays hidden while another live copy holds the controller (restoring from its
  file would fight it); a read-only run (H1) never sets the mode (the restore skips it when nothing changed and the
  controller is in hardware mode); a key table that was written but cannot be read at restore time is written back from the
  copy; the heartbeat uses the GET/SET waits. Added in review: a file with this copy's pid but another process start time is
  a crashed copy's (pid reuse), not this copy's.
- For K2: the app treats 2 s without gamepad reports as "asleep" (inactive). If software mode ever stopped the report
  stream, the guard would see a power cycle and the run would end; H3 must read that as a result, not an error.

### K2 result (2026-11-29)

Built and unit-tested only (scripted core events, a fake controller under the session); not installed, nothing sent to the
controller. Format and rules: `docs/protocol/developer-mode-files.md`, "Controller ops, questions and the power step".

- `DevControllerOps.swift`: the op vocabulary, records, validation. `DevModel`: kinds `ask` and `power`, step fields
  `controller` and `consent` (a step field, not under `expect`), `expect.choices` (a list or `"lights"`: the `onDevice`
  lights plus "Nothing lit", "More than one", "Somewhere else"), ask `seconds` up to 600 (120 for the other kinds),
  attempt keys `controller`, `answer`, `answeredMs`, `timedOut`, `softwareEvents`, `consumer` (absent when empty, so old
  recording templates keep their report bytes), header `controllerChanged` and `restore`.
- `DevRunCore`: phases `.controller`, `.ask`, `.power`, state `.restoring`; the consent flag (set only by "Go on", which
  also emits `grantConsent` for the lease); Stop, Esc, Skip or a time-out on the consent ask end the run with nothing
  written; Back, re-run and "Re-run failed" refused for op templates; every op except the three reads must be accepted
  (unless `expectRefusal`), and the shell stops at the first failure; Stop during ops waits for their result; the report
  after the restore result (10 s deadline); `restoredEarly` ends the run; the power step (off then on, 120 s, suspension on
  and off); a run that sent nothing gets `restore = nothing was sent`; a template with ops has no `paths`.
- `DevSession`: lease at Start (refused with the guard's reason), ops one by one, the restore, the taps (0x03 software
  events on the control interface, 0x11 for every template that records the receiver), Cmd-Q (the guard's restore ends
  the run and writes the report before `willTerminate`; otherwise `finishForTermination` writes it as not confirmed).
  Added in review: once the restore begins, a step's op list still being worked through sends nothing more.
- UI: answer buttons `dev.ask.<i>` (no shortcuts), Back / re-run / "Re-run failed" hidden for op templates, Pause hidden on
  questions, ops and the power step, "Putting the controller back…" in place of Start and Stop during the restore.
- `scripts/tools/controller-tests.py` (generic per-step dump) with its tests.
- For K3: put a question's ops on the ask step itself (ops first, then the question); the consent ask has none; a timed
  ask needs at least one button ("Now"); after a `restore` op a later `lights` still validates, so H3 repeats
  `softwareMode`; whether 0x03 events arrive (and on which page) is first seen in H4; the reader's per-question lines key
  off `stepId`, `answer`, `controller[].value` and the counts.

### H1 result (2026-11-29 13:58, row 13, run `2026-11-29T13-58-11_driver_hw-read.json`)

Complete; nothing written (`controllerChanged: false`; the restore only read the mode back: 1, the controller's own).

- **Mode:** 1 (the controller's own).
- **The key table can be read.** Close `05 01 01`, open `0D 01 02`, probe `09 01` → payload `00 0E 20 …` (0x20 = 32
  bytes), read `08 01` → `01 01 08 00` then the 32 bytes straight after the status (the next bytes are zero padding).
- **What the controller holds:** `00 01×14 00 01×8 00 00 00×5 01`, by byte:

  | Bytes | Keys (OpenLinkHub's names) | Value |
  |---|---|---|
  | 0, 15, 25 | not keys | 0 |
  | 1–14 | D-pad, A X Y B, LB RB, LT RT, stick presses | 1 |
  | 16–23 | Lock, Menu, paddles P1–P4, SAX S1 S2 | 1 |
  | 24 | Power | 0 |
  | 26–30 | G1–G5 | **0** |
  | 31 | Profile | 1 |

- **The guard did not accept it,** because byte 0 is 0 and rule 4 asked for 1 (OpenLinkHub forces 1 when it writes). The
  unused bytes 15 and 25 are 0 too, so byte 0 being 0 is the controller's own value, not a misread.
- **Consequences:**
  - The all-keep fallback (every byte 1) would *change* nine bytes if it were ever written back (0, 15, 24–30). Rule 4 must
    put back exactly what was read and never fall back to a table the controller did not have.
  - **G2–G4 are already 0.** H5's `keysToApp ["g2","g3","g4"]` would write the same values: it tests nothing as designed.
    So 0 on a G key does not stop its volume key; either 0 does not mean "to the app" for those keys or the volume key does
    not depend on the table.
  - Profile is 1, so H4 (Profile → 0) still changes one byte as planned.

### H2 first runs (2026-11-29 14:09–14:13, row 14 version 1, three runs, each stopped by the owner)

Every run ended with the controller put back (`controllerChanged: false`, read-back mode 1); the in-flight file was gone
afterwards.

- **A colour in the controller's own mode:** `lights` accepted (status 0) in all three runs, but the owner saw no light change.
  So the write is taken, but only software mode shows it (U2, first half).
- **Software mode alone** (mode read back 2): "No change" in one run, "They went dark" in another: not settled yet.
- **LED 1 (index 0) white, the rest dark: the whole light bar** (U1, first LED).
- **LED 2:** the bar went off and nothing else lit; the owner found no answer that said so ("Light went off"), so the run was
  stopped there. Fixed below (answer "All lights off", first).

### H2 result (2026-11-29 14:39, row 14 version 2, run `2026-11-29T14-39-41_engine_hw-lights.json`)

Complete. The owner used Back twice (to `own-mode-led` and to `consent`); the report notes both. Restore confirmed (mode read
back 1, the lighting handle closed without a refusal; `controllerChanged: false`); no in-flight file afterwards. Profile at
start and end: slot 2, Green.

- **U1, which LED is which:** LED 1 (index 0) → the light bar; LEDs 2–9 (indexes 1–8) → "All lights off": none of them
  lights anything the owner can see. With all nine magenta the owner saw "all of them" magenta. So, on this controller, the
  app's colour reaches the visible front light through index 0 only.
- **U2, software mode:** a colour sent in the controller's own mode is accepted but not shown (as in the first runs);
  software mode alone changes nothing visible ("No change"; one earlier run said "They went dark"); in software mode every
  colour asked for is shown.
- **U2, after the restore: the light did not come back to Green** ("No, another colour"), although the controller is in its
  own mode again and still reports slot 2. **The owner: "It was like raimbow runing from left to right"**: back in its own
  mode the controller plays a moving rainbow along the bar (so the bar has several segments the firmware can drive, though
  the app reached them only as one, index 0), not the profile's green. **Pressing Profile once round (3 presses) brought
  Green back** (the owner, 14:45). So after any lights test the controller is fully back only after a Profile round: rows 14
  and 15 end with the Full check's Profile step (as rows 16 and 18 already do), the question "Is the light back to …?" gets a
  "moving rainbow" answer, and a restore that closed the lights says so in its note.

### H3 result (2026-11-29 15:47, row 15 version 3, run `2026-11-29T15-47-28_engine_hw-software-mode.json`)

Complete. Restore confirmed (mode read back 1, `controllerChanged: false`, the rainbow note shown); the owner saw the
profile colour back ("Yes") and the closing Profile step passed; no in-flight file afterwards.

- **Report 0x06 shows software mode by itself: byte 15 bit 0x02.** It is set in every report from about 0.15 s after
  `softwareMode` and clear in the controller's own mode, so the app can see the mode without asking.
- **U3, without a keep-alive** (no heartbeat, the app's own reads paused): byte 15 went back to 0x00 **60.4 s** after
  software mode began, so the controller falls back to its own mode after about a minute without host traffic. The owner did
  not see the moment (nobody pressed Now in the 600 s); afterwards mode read 1 and the owner saw the lights off.
- **U3, with the keep-alive** (`12` to targets 8 and 9 every 10 s): the controller stayed in software mode (byte 15 = 0x02
  through the later A and paddle steps), but **the magenta stopped after about 16 s** (the owner pressed Now at 16.4 s). So
  the keep-alive holds the mode, and a colour written once does not stay lit: the lights need writing again (ZeroCue rewrites
  every 45 s). How often is open.
- **Software mode removes the profile echo of the paddles.** Paddle outer right in the controller's own mode: its paddle bit
  (byte 14 0x08) **plus D-pad right** (hat 2, the green profile's echo); in software mode: **its paddle bit only**, hat
  neutral. A is the same in both modes (byte 12 0x01).
- **Software events (input report 0x03) arrive in software mode**, on the control interface, from the controller
  (source byte 01): `03 01 02 <u32 LE mask>`, A = bit 5 (0x20 in byte 3), Paddle outer right = bit 18 (0x04 in byte 5, which
  OpenLinkHub calls P1), about 40–60 ms after the same press in report 0x06. They came although A's and the paddles' key-table
  bytes are 1 (ZeroCue's code reads them the same way).

### H4 result (2026-11-29 17:10–17:13, row 16 version 1, three runs: `2026-11-29T17-10-24`, `17-11-49`, `17-12-53`)

Every run ended with the controller put back (`controllerChanged: false`, mode read back 1); no in-flight file afterwards.
Run 3 put the key table back during its Profile step (read-back "key table: as it was", byte 31 = 01 again); run 2's
end-of-run restore did the same.

- **Run 1: the key table did not open** (`0D 01 02`, status -2, no answer in 2 s). `keysToApp` was refused as rule 4 asks
  ("the key table could not be read, so nothing is handed over"); the owner stopped the run. Runs 2 and 3 opened it.
- **Run 2:** the owner went Back from `handed-press` to `software-press`, and that redo ran with Profile already handed over
  (the report notes it); then stopped. **Run 3** complete, but `handed-press` skipped. **The owner: "couldn't complete
  skipped test".**
- **Why the step could not finish:** with Profile handed to the app, the press **no longer appears in report 0x06** (byte 14
  bit 0x01 stays clear); it arrives **only as a software event**, `03 01 02 00 00 00 80` = bit 31 (Profile's place in the
  key table): 4 presses in run 2, 10 in run 3, press and release each. The record step waits for the press in report 0x06,
  so it never started. A template mistake, fixed in version 2.
- **Profile, by mode** (the slot is property 0x6E, read after each press):

  | Mode | Report 0x06 byte 14 bit 0x01 | Software event bit 31 | Slot after the press |
  |---|---|---|---|
  | The controller's own | yes | no | moved in run 2 (Blue → Red); not in runs 1 and 3 (each the first press after a restore) |
  | Software mode, table untouched | yes | yes (≈30–60 ms later) | never moved (3 runs) |
  | Software mode, Profile handed to the app | **no** | yes | never moved (2 runs, 14 presses) |

- **So software mode alone stops Profile from switching the controller's profile;** handing the key to the app also takes it
  out of the gamepad report. With H3 (the paddles' profile echo stops too), software mode plus the keep-alive gives the app
  the Profile button and the paddles, without the controller's own profile in between.
- **The software event's bit numbers are the key table's indexes:** A = 5, Paddle outer right = 18, Profile = 31.
- **Open:** the owner answered "Yes" to "Did the light change colour on that last press?" (a handed-over press), although the
  slot never moved. Either the light changes without the profile changing, or it changed for another reason (software mode
  began about 6–14 s before those presses). Version 2 asks what the light did after each of the three presses.
- **The slot drifted across the runs:** runs 1 and 2 stopped before their Profile step, so their own-mode presses stayed:
  Green after row 15 → Blue (run 2's start) → Red (run 3's start). Run 3's Profile step brought it back to Red, its own start,
  not Green.

### H4 fixes (2026-11-29)

Built and unit-tested (1634 Swift + 161 Python tests); installed app-only 17:33 on driver 24, layout and mapping equal to
`pre-h4fix-1129-1731`. Not run on the controller yet.

- **A press that shows only as a software event now counts.** In a record step's ready phase a rising bit in a software event
  (`03 01 02 <mask>`) of a control the step records starts the window, as a receiver frame does. The control is found from the key
  table's indexes in the hardware description (passed into the run core's setup; nothing about Profile or 31 is in the core). The
  previous mask is kept over the whole run, so a key already held when a step begins is not a rise.
- **One press, not two.** Where both arrive (software mode, key not handed over: the report first, the event 30 to 60 ms
  later), two rises of the same control less than 150 ms apart count once, in either order. Only record steps use the events;
  digital steps are unchanged. An attempt opened by an event has `pressSource: "softwareEvent"`.
- **A press that may show nowhere.** New `expect.noPressSeconds` on a record step: with no press from either source 10 s after
  Go, the step ends by itself, recorded as "No press reached the app in 10 s." (`timedOut: true`, a result, not a failure or a
  skip) and the run moves on. No existing mechanism fitted: a record step's `seconds` only starts at the first press, and the
  timed ask is a question.
- **Row 16 is version 2:** every press is followed by a light question with `readProfile` first (the slot read now belongs to the
  press just made), the six answers above ("Nothing happened" and "Went off" near the top), and the handed press carries the 10 s
  rule and the text "If nothing happens, wait: this step moves on by itself after 10 s." **Row 18 is version 2:** its press
  after switching on takes the 10 s rule, its colour question the same six answers.
- **The profile left behind.** A run that ends (complete, stopped, failed, Cmd-Q) on another slot than it began on says so in the
  end-of-run note and in the report's `notes`: "The controller is on Green now; it began on Red. Press Profile until it is Red
  again." Nothing is said when the start slot or the last reading is unknown, or when they are the same.
- **The reader** (`scripts/tools/controller-tests.py`) reads row 16 versions 1 and 2 (per press: receiver reports, software
  events, the slot read after it, the owner's answer, the "No press reached the app" outcome) and row 18's new question and
  outcome, and prints the leftover-profile note on a line of its own.

### H4 result, version 2 (2026-11-29 17:44–17:46, row 16 version 2, runs `17-44-02`, `17-45-21`, `17-45-38`)

All three ended with the controller put back (`controllerChanged: false`, mode 1, the key table read back "as it was"); no
in-flight file afterwards. `17-45-38` is complete; `17-44-02` was stopped at the last question, `17-45-21` right after Go on.

- **The fix works:** the handed-over press opened its step from the software event (`pressSource: "softwareEvent"`) in both runs
  that reached it.
- **The complete run** (started on Green):

  | Press | Slot after it | The owner: what the light did | Seconds since software mode began |
  |---|---|---|---|
  | The controller's own mode | Green → Blue | Changed colour | — |
  | Software mode, table untouched | Blue (unchanged) | Nothing happened | answered at 12.6 |
  | Profile handed to the app | Blue (unchanged) | **Went off** | pressed at 16.4 |

- **U4, answered:** a Profile press handed to the app does not switch the controller's profile, and software mode alone already
  stops it (every software-mode press in five runs left the slot where it was). Handed over, the press reaches the app only as
  software event bit 31.
- **The light in software mode goes off about 16 s after software mode begins, whatever is pressed:** H3's magenta stopped at
  16.4 s; here "Went off" at 16.4 s; in `17-44-02` "Changed colour" for the software-mode press was answered at 16.9 s; version 1's
  "Yes" covered presses at 13.7–21.4 s. So the colour answers in software mode describe this time-out, not the press. With H3
  (the keep-alive holds the mode but not the light), the app must drive the light itself in software mode and write it again
  in less than 16 s.
- **After the controller is given back, the first Profile press often does not switch the profile:** the complete run needed 3
  presses for Blue → Red → Green; `17-44-02`'s first press stayed on Red (the owner went Back, the second press moved it to
  Green); version 1's run 3 Profile step "back after 1 press" without the slot moving. It looks as if the first press only
  brings the profile colour back. Likely, not proven.
- **The leftover-profile note** worked (`17-44-02`: "The controller is on Green now; it began on Red…"), but that run had
  begun on Red only because of the earlier drift, so the note pointed away from the owner's own Green. The owner kept Green.
  The note names the run's start, which is right only when the run began on the owner's colour.

### H5 result (2026-11-29 21:28–21:30, row 17 version 2, run `2026-11-29T21-28-48_engine_hw-gkeys-to-app.json`)

Complete, the controller put back (`controllerChanged: false`, the controller's own mode, the key table read back "as it
was"); no in-flight file afterwards. The works-again step passed: G4 muted and unmuted the Mac (2 mute changes, 81 % before
and after). The owner answered "Yes" to "Did the Mac's sound change on the last three steps?".

**The owner went through the run once, then went Back to the start and ran it again.** The second time the controller
was still in software mode with G2–G4 set to 1, so that pass's "own mode" and "software mode alone" steps were not what their
names say (the report notes each Back; the reader's "what the run found out" lines use the last attempts and are misleading
here: "G4, own mode: software events 6" is the changed controller). The table below is the first pass (`superseded`
attempts, 12.6–33.6 s).

| Step (first pass) | G-key byte | Mode (report 0x06 byte 15) | G key in report 0x06 (byte 13) | Mac media key, report 0x11 | Software event |
|---|---|---|---|---|---|
| G4, the controller's own mode | 0 (as on the owner's controller) | 0x00 | 0x40, twice | `11 04` / `11 00` twice: mute, unmute | none |
| G4, software mode alone | 0 | 0x02 | **none** | **none** | bit 29, twice |
| G2 set to 1 | 1 | 0x02 | 0x10, twice | `11 02` twice: volume down | bit 27, twice |
| G3 set to 1 | 1 | 0x02 | 0x20, twice | `11 01` twice: volume up | bit 28, twice |
| G4 set to 1 | 1 | 0x02 | 0x40, twice | `11 04` twice: mute | bit 29, twice |

The second pass (every step in software mode with the byte at 1) gave the "set to 1" row for every G4 step, and one Profile
press there (byte 1, software mode) showed in report 0x06 (byte 14 0x01) and as software event bit 31 and left the slot on
Green, as in H4.

- **U5, answered.** The key-table byte counts only in software mode; in the controller's own mode G4 mutes although its byte
  is 0.
  - **0, the app's:** the press reaches only the app, as a software event. The controller sends no volume or mute key and
    no button in the gamepad report: the same as Profile handed over in H4.
  - **1, the controller's:** the key does its own function (G2 volume down, G3 volume up, G4 mute), shows in the gamepad
    report, and the app gets a software event as well.
- **So in software mode the app sees every G-key press either way and decides per key whether the controller's function
  also runs.** A G2–G4 remapped in the app can stop changing the Mac's volume at the controller (byte 0), with no
  interception of the media key (`docs/protocol/envision-pro-receiver.md`, "G2–G4"), as long as software mode is held. The
  app then has to deliver the press itself, since it is no longer in the gamepad report.
- **Software mode held for the whole run** (byte 15 0x02 from 18.3 s to the restore at 85 s; it was set again at 59.7 s on
  the second pass, so this run does not test H3's 60 s time-out).
- **Open: Back to an earlier step does not put the controller as that step first had it.** Back redoes the ops of the step it
  lands on and of later steps (K3 fixes, rule 3), but `own-mode-g4` has only `readKeyTable`: nothing sets the controller's
  own mode or the table back. The same gap as row 16's "Back over `keysToApp`". Fix to plan: on a Back past a step that
  changed the controller, restore first, then redo the ops of every step up to the one landed on; the reader marks an
  attempt that ran after such a Back.

### H6 first run (2026-11-29 21:44, row 18 version 2, run `2026-11-29T21-44-11_engine_hw-after-power-off.json`)

Ended at the power step, the controller put back (`controllerChanged: false`, the controller's own mode, the key table read
back "as it was"); no in-flight file afterwards. The owner switched the controller off and on (off for 3.6 s). The run's power
step saw it come back; then the guard restored and ended the run ("given back early because the controller was switched off
and on"). **U6 is not answered:** the restore ran before anything was read after switching on.

- **Cause.** The run and the guard both follow the device's status, but the guard hears it a main-queue turn later
  (`App.swift` passes `statusChanged` to the control channel with `DispatchQueue.main.async`; Developer mode's sink sends it
  at once). So the power step ended, and lifted the guard's hold, while the guard still had the controller off, and the
  "active" that came next looked like a power cycle outside the step. The unit test let the guard hear both changes before
  the hold was lifted, which is not the order in the app.
- **Fix.** A power step that ends while the guard still has the controller off leaves a mark on the lease. The next "active"
  belongs to that cycle and is not restored; a cycle after it restores as before. Two new tests: the app's order (it fails
  without the fix) and a power step that ends with the controller on.
  Built and unit-tested (1636 Swift + 161 Python tests); installed app-only 21:53 on driver 24, layout and mapping equal to
  `pre-h6fix-1129-2148`. Not run on the controller yet.
- **Seen in passing:** while the owner switched the controller off, report 0x06 showed byte 12 0x40 and software event
  bit 16 (key-table index 16, not named in the hardware description, byte 1 on the owner's controller). Which control that
  is, is not known: the receiver doc names the centre power button Start (button 11), and OpenLinkHub calls index 16
  "Lock". The app-profiles plan's row 20 settles it.

### H6 result (2026-11-29 22:05, row 18 version 2, run `2026-11-29T22-05-05_engine_hw-after-power-off.json`)

Complete, on the fixed build: the power step held (the controller off for 5.5 s, no restore until the end). The controller put
back (`controllerChanged: false`, the controller's own mode, the key table read back "as it was"); no in-flight file afterwards;
the closing Profile step passed (Blue → Red → Green, two presses, each one stepped).

- **U6, answered: switching the controller off and on undoes everything the app changed.**
  - **Software mode is gone:** the first report after it came back has byte 15 at 0x00, and the mode read 1, 6 s later.
  - **The key table is the owner's again:** read after switching on, all 32 bytes equal the reading taken before the change
    (Profile byte 1, not the 0 written).
  - **Profile is the controller's again:** the press after switching on came in report 0x06 (byte 14 0x01) with no software
    event, and it stepped the slot (Green → Blue; the owner: "Changed colour").

  Both readings were taken before the run's restore (17.7 s and 33.8 s; the restore at 40.4 s), so the controller reset itself.
- **What it means:** nothing the app writes is kept by the controller. Without the app, or after an app crash, switching it off
  and on gives the owner the controller's own settings back (with H3: so does a minute without host traffic). The app has to
  set software mode, the key table and the lights again every time the controller comes on.
- **The first Profile press after switching on did not step the slot** (it stayed Green; the owner went Back and pressed
  again, and that press stepped it). With H4, that is the fourth time a first press after the controller returned to its own
  mode did nothing visible. This run's own restore was followed by two presses that both stepped, so the pattern is not simply
  "after a give-back". Still not explained.
- The owner went Back once (from the colour question to the press); the report notes it. Back here crossed no controller
  change (the power cycle had undone it), so both attempts ran as the first did.

### K3 fixes after the owner's first runs (2026-11-29)

Built and unit-tested (1613 Swift + 153 Python tests); installed app-only 14:31 on driver 24, layout and mapping equal to
`pre-k3fix-1129-1430`.

- **The key table is put back exactly as read.** Acceptance is the length plus "every byte is 0 or 1"; `fixed` is gone from
  the hardware description and the all-keep fallback can never be written (rule 4).
- **H5 sets G2 to G4 the other way** (new op `keysToController`, version 2, steps `changed-g2`, `changed-g3`, `changed-g4`).
- **Back is always there** (the owner: "also always include step back") in a run with controller ops (rule 3): the ops of the step it lands on, and of every later step, are
  done again; consent stays given; the report notes a Back after the controller was changed.
- **Answers that fit what the owner sees:** H2 `own-mode-led`, `led-0` to `led-8`, `all-magenta`; H3 `after-alone`,
  `given-back` (versions 2). The LED 1 run showed the whole light bar, so the bar's parts are gone from the answers.

## Review (v2)

Review of v1, 2026-11-29, read-only, against the code. Every finding was checked; the main claims were confirmed in the
code (`DevSession.swift:357` synchronous termination, `DevModel.swift:377` 120 s limit, `DevRunCore.swift:1785-1787`
report before path restore, `DevSession.swift:502-503` 0x11 tap only for volume steps, `EnvisionProControl.swift:416-422`
hardware mode restored before the reads, `DeveloperRun.swift:160-173` bare-key Back and Skip).

| # | Severity | Finding | Where it went |
|---|---|---|---|
| 1 | blocker | Restore cannot run on Cmd-Q (termination path is synchronous, replies hop through main) | rule 6 |
| 2 | blocker | Writes possible without the owner's yes (Skip, Back, re-run, `requires` skipping the ask, local templates) | rule 3 |
| 3 | major | Restore fails from hardware mode, closed handles, open handles left behind; writes a table H2 never wrote | rule 5, close-then-open |
| 4 | major | Report written before the restore | K2.5 |
| 5 | major | The pure core has no place to wait for ops; resume after a mid-run restore | K2 intro, rule 5 (a run ends on any early restore) |
| 6 | major | H2's hardware-mode probe contradicts the refusal rule | `expectRefusal` |
| 7 | major | H3's asks exceed the 120 s limit | ask `seconds` up to 600 |
| 8 | major | H6's power step cannot be a record step (needs a control, pauses on controller off) | kind `power` |
| 9 | major | Key tests confound software mode with the key byte; three Profile presses return the slot; "GETs answered in software mode" unproven | control steps in H3/H4/H5, one press + `readProfile`, `readMode` in H2 |
| 10 | major | 0x11 reports not recorded on record steps | K2.4 |
| 11 | major | Key-table read format and acceptance unpinned; `Reply` keeps 4 bytes; "ZeroCue writes all-keep" was wrong (it writes 0 at G5) | rule 4, read sequence, full payload |
| 12 | major | A second GDHub copy talks to the controller; launch restore while the first copy lives | rule 7 |
| 13 | minor | H1's software-mode fallback writes without consent | H1 has no fallback |
| 14 | minor | Hex string in the description; heartbeat targets and default | decimal, `targets`, on by default |
| 15 | minor | Handle ops share the 0.6 s timeout | 2 s timeout, 1 s drain |
| 16 | minor | Two sleep controls; queued apply; spinner flicker | rule 9, heartbeats do not flip `isBusy` |
| 17 | minor | `{profileStart}` not filled in ask steps | K2.2 |
| 18 | minor | "lights" choices would offer the Mute light | `onDevice` |
| 19 | minor | A text field fights the bare-key shortcuts | no text field |
| 20 | minor | After a power cycle the 0x3A09 interface also has page 0xFF42 | rule 7: restore on the linked identity only |
| 21 | minor | Docs and wiring: "never asks the controller", how `DevSession` reaches the channel, Mac sleep | K2 intro, K2.6, rule 5 (Mac sleep restores) |
