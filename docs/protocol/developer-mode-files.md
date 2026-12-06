# Developer mode: template and report files

Developer mode asks the owner to do a short, guided set of things on the controller (a **template**) and records what
the virtual pad sent for each (a **run report**). Both are plain JSON, schema 1. The model lives in
`Sources/GDHub/Developer/DevModel.swift`; the plan is `docs/plans/developer-mode-plan.md`.

Decoding is tolerant on both sides: a missing key takes its default, an unknown key is ignored. Only the `schema`
number decides whether a file is understood: **a file with a schema newer than 1 is refused** by the app and by the
compare tool (exit 2).

## Where files live

| What | Where |
|---|---|
| Built-in templates | the app bundle, flat, `dev-script-<id>.json` (source: `Sources/GDHub/Resources/`). Read from the bundle each time, so a shipped fix reaches every Mac. Shown as "built-in". |
| Local templates | `~/Library/Application Support/GDHub/dev-scripts/<id>.json`. Shown as "local"; one with a built-in's id overrides it ("local override"). "Reload" re-reads the folder. |
| Run reports | `~/Library/Application Support/GDHub/dev-runs/<yyyy-MM-ddTHH-mm-ss>_<path>_<templateId>.json`. `<path>` is the effective path (the requested one if none was observed), characters other than letters, digits and `-` become `-`. Written atomically (temp file, then rename). |
| In-flight marker | `dev-runs/.inflight`: `{pid, processStart, snapshot, writtenValue, startedAt}`. Exists only while a run has changed the input path; on the next launch it lets the app put the path back after a crash. Not a report; ignore it. |
| Controller in-flight file | `dev-runs/.controller-inflight`: `{pid, processStart, keyTableCopy, keyTableCopyRead, keyTableWritten, softwareMode, opened}`. Exists only while a run has changed the controller itself (software mode, the lights, the key table); the next launch gives the controller back its settings after a crash. Not a report; ignore it. See "Controller ops". |

`GDHUB_SUPPORT_DIR` moves the whole support directory (tests use it).

## Template format

```
{ schema, id, version, title, notes, paths?, recordReceiver?, underHold?, requires?, device?, match?, steps: [ step ] }
```

| Field | Type | Default | Meaning |
|---|---|---|---|
| `schema` | int | 1 | Format version. Newer than 1 is refused. |
| `id` | string | required | `^[a-z0-9-]+$`. Also the file name part and the id reports carry. |
| `version` | int | 1 | Bump when the steps change in a way that matters for comparison. Must be 1 or more. |
| `title` | string | "" | Shown in the picker. |
| `notes` | string | "" | When to use this template. Every template devised for a test is committed with one. |
| `paths` | [string]? | absent | One pass per entry, in order, each of `engine`, `shadow`, `driver`. Absent = run once on the target chosen in the bar. See "paths" below. |
| `recordReceiver` | bool? | absent | `true` = every step stores the receiver's reports under `receiver` (see "Recording the receiver" below). Absent = only `record` steps do. Left out of the file when absent, so a template without it keeps its bytes. |
| `underHold` | bool? | absent | `true` = the run keeps the engine's controller-hold ("Let GDHub run the controller"): it does not have the hold give the controller back first, so it may ask the controller for nothing (a template with controller ops and `underHold` is refused). Absent = a run that takes a controller lease makes the hold give the controller back first, waits for the restore, and the hold sets up again when the run ends. For the app-profiles rows 21 to 24. Left out of the file when absent. |
| `requires` | object? | absent | What the whole template needs before Start is worth pressing (a step's own `requires` is a different thing, below). `{ "hold": true }`: the engine's controller-hold ("Let GDHub run the controller") must be on and holding, which the picker reads from the app's mirror of the engine status (`EnvisionProDevice.hold`, fed by `ControllerStatusModel.hold`); until it is, Start is disabled with a plain reason in the bar (`DevRequirementCheck.holdBlock`): in-app and display-only copies "only the installed app with its background engine does", the setting off "Turn on Controller → Let GDHub run the controller first", the hold still setting up, paused, stopped or waiting for the controller, each its own sentence. A template with controller ops and `requires.hold` is refused, as with `underHold`. A newer build's unknown keys are ignored. Left out of the file when absent. For row 21. |
| `device` | string? | absent | The controller the row is for: a `DeviceRegistry` id (`omega`) or `any` ("Every controller"). Absent = the Envision Pro, and left out of the file, so the Envision's rows keep their bytes. A listening template (one with `match`) must name one controller, not `any`. See "Listening templates". |
| `match` | object? | absent | What a **listening** template reads: `{ vendorId, productIds, usagePages?, usbInterfaces? }`. Absent = an ordinary row. See "Listening templates". Left out of the file when absent. |
| `steps` | [step] | [] | At least one. |

### Step

| Field | Type | Default | Meaning |
|---|---|---|---|
| `id` | string | required | Unique in the template. Reports pair steps by this id, so keep it stable. |
| `kind` | string | required | `rest`, `stick`, `trigger`, `digital`, `held` (an item that must stay held for the whole window; see "held steps" below), `record` (no verdict; see "Recording the receiver" below), `ask` (a question for the owner), `power` ("switch the controller off, then on") or `listen` (a listening template only; see "Listening templates"); `ask` and `power` are described under "Controller ops, questions and the power step". A build that does not know a kind refuses the template visibly ("unknown kind"). |
| `controls` | [string] | [] | Ids from the control layout (`layout.controlsByOrder`). At least one, except for `rest`, which takes none. The control's layout kind must fit: `stick` needs a stick, `trigger` a trigger, `digital` a button (D-pad, paddles, SAX, G keys, Profile and Start count as buttons), `held` and `record` a button or a trigger. |
| `title` | string | "" | The instruction headline. |
| `detail` | string | "" | The line under it. |
| `seconds` | number | by kind | Length of the capture window. Range 1...120; outside is clamped with a warning. Defaults: rest 3, stick 5, trigger 3, digital 3, held 5, record 20. The ring shows it; a step may end earlier when its goal is reached. An **ask** step has its own limit, 1...600, and no default: without `seconds` the question waits for the owner; a `power` step waits 120 s unless `seconds` says less. |
| `readySeconds` | number | 2 | Minimum "hands off" time before Go. Range 0...30. The hands-still gate can extend it. |
| `releaseSeconds` | number | 0.5 for stick, trigger and held, else 0 | Tail after the window where the owner lets go. Range 0...10. |
| `expect` | object? | by kind | Overrides of the judge. Flat; only keys that fit the step's kind apply, the rest are ignored. |
| `requires` | object? | absent | `{ "mapping": { "<control>": "<output>" } }`. If the control does not currently send that output (see "requires" below), the step is recorded as `skipped` with the reason, not failed. |
| `controller` | [op]? | absent | Named operations on the controller's own channel, done in order at the step's start, before its ready phase. See "Controller ops, questions and the power step". Left out of the file when absent, so a template without it keeps its bytes. |
| `consent` | bool? | absent | Ask steps only: `true` makes this the **consent ask**. Left out when absent. |
| `actions` | [object]? | absent | Held steps only. The one action is `{ "toggleInputPath": { "values": ["driver","engine"], "intervalMs": 3000, "count": 12 } }`; see "held steps" below. Without the background engine (in-app mode) the step is recorded `skipped` ("needs the background engine"). |

`expect` keys: stick `minReports` (100), `extent` (0.40), `deadZone` (0.12), `otherStickStill` (true),
`requireReturn` (true), `flicks` (absent) and `requireDirections` (true); trigger `peak` (0.90), `release` (0.05)
and `times` (1); digital `items` (`{buttons:[...], hat:"N"..."NW", guide:bool}`, replaces the simulated expectation;
empty means "nothing on the pad"), `times` (2) and `volume` (absent; `"unchanged"` or `"changes"`, see "Volume
checks" below); held `item` (`RT`, `LT`, a button name such as `A`, `D-pad left`,
or a hat direction `N`…`NW`; absent = derived from the control), `minLevel` (0.5, the trigger value that counts as
held) and `releases` (absent; a list of the step's own controls that must be let go while the item stays held, see "Held
steps" below); record `rises` (absent; how many presses in all the step asks for, see "Recording the receiver" below) and `noPressSeconds`
(absent; the step ends by itself when no press has reached the app this long after Go, see "Recording the receiver" below);
digital `builtInEcho` and digital, trigger and held `background` (see "Paddles, SAX keys and the hiding check" below);
digital `profileBack` (absent; see "The Profile step and the light colour" below); ask `choices` (a list of answers, or the word `"lights"`; see "Controller ops, questions and the power step").
`items` may also carry `lt` and `rt` (`true` = the pad's trigger that the step pulls all the way, the other one staying
still; left out of the file when false).

- `times` (digital) is how many times every expected item must go down and up ("Tap A 10 times" = 10). On a trigger
  step it is the number of **full pulls**: the pad's value reaches `peak` and is then released to `release` or less,
  that often (default 1). It must be 1 or more.
- `flicks` (stick) replaces the four-direction circle: the pad's stick must leave the dead zone from rest at least that
  many times (an *onset*: outside the `deadZone` after having been inside it for at least 60 ms, the same rule the
  latency uses), with the usual return to centre at the end. `minReports` then applies only if the step sets it.
  Must be 1 or more and only on a `stick` step.
- `requireDirections: false` drops the four-direction (extent) check of the stick rule; flick steps set it.

### `requires`

`requires.mapping` names what a control must send **at the moment the run starts**; it compares the control's effective
output (`ControlMapping.effectiveOutput`: what Mapping set, or the control's factory output when nothing was set) with a
value from a closed, lowercase vocabulary:

- a pad output: `a b x y lb rb lt rt view menu l3 r3 guide dpad_up dpad_right dpad_down dpad_left` (`"g1": "y"`);
- `nothing` (`"g2": "nothing"`: the control sends nothing, and for G2–G4 that also means the volume function is off);
- `built_in` (`"g4": "built_in"`: the control keeps its own function; valid for `g2`, `g3`, `g4` and the six paddle and SAX
  keys, where it is "Controller's profile": the button the controller's own profile gives the key).

The controls are the remappable ones (a b x y lb rb lt rt view menu l3 r3, the four D-pad directions, start, profile,
g1–g5). Learned bindings are not compared. A miss skips the step in the owner's words: `needs G1 → Y: set it in Mapping`,
`needs G2 → Nothing: set it in Mapping`, `needs G4 left at its built-in function: Reset it in Mapping`, `needs Paddle inner right on Controller's profile: Reset it in
Mapping` (`Reset it` when the wanted output is the control's factory one).

Start is blocked when **every** step of the selected template would be skipped for an unmet `requires.mapping`: the bar
says `Needs G1 → Y: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)` (several needs are joined
with `; `, each in the owner's words: `G2 → Nothing`, `G4 at its built-in function`, `Paddle inner right on Controller's profile`). When only some steps are unmet the
run starts and those steps are recorded as skipped with their reason. The runner never sets a mapping itself.

Developer mode under remaps: a digital, trigger or held step expects what the virtual pad shows for the control **under the
current mapping** (G1 sent to Y expects Y; A and B swapped, A expects B; LT sent to RT: a pull of LT expects RT and the
pad's LT staying still; G1 sent to LT expects one full LT pull per press and RT still). Trigger remaps are judged: the
step skip of step 1 ("trigger remaps are checked after the next driver update") is gone. The window of an `lt` / `rt` step
opens on the physical pull of that trigger, not on the pad's trigger value. A trigger or held step also fails when a
button the step did not ask for changes on the pad ("unexpected change on B"). When the pad's trigger a control is mapped
to cannot be worked out (the expectation is empty), a trigger or held step on `lt` / `rt` judges that trigger itself, as
before.

When a Driver pass cannot be confirmed because the driver cannot express the current mapping (build 24 cannot hide a
paddle's own button or pull a trigger from a button), the question reads `Driver pass cannot be confirmed: <the engine's
mapping note>. Press Stop to keep the App result, or Reset that remap first.` Pressing Stop there ends the run with
the App pass as its result: the Driver pass is **stood down** (the chip row shows a grey "stood down", the report gets
the note `Driver pass not run: this driver version cannot take this mapping (<note>). The App pass is the result of this
run.`, and no report is written for the pass that did not run).

### Volume checks (`expect.volume`)

A **digital** step may say what the Mac's volume must do while its key is pressed: `"unchanged"` (the key is silenced
or sent to the pad: G2 → Nothing, G3 → RB) or `"changes"` (the key kept its built-in function: G4 mutes and unmutes).
Anything else, or a non-digital step, is a validation error. It is judged on **counted change events**, not on two
samples, between the step's Go and the end of its release tail (give such a step `releaseSeconds: 1`):

- CoreAudio property listeners on the default output device (software volume on the main element, else channels 1 and
  2; mute; and the default-output-device property itself). Observation only, no permission; nothing sets a volume.
  A notification counts only when the value really differs from the one before.
- Raw **0x11** reports from the receiver's Consumer Control interface (interface 4: `11 01` volume up, `11 02` down,
  `11 04` mute, `11 00` release). They arrive whether or not the Mac acts on the key, so a silenced key still proves it
  was pressed. They are read by the app's existing HID reader (a plain non-exclusive open, never a seize).

| Verdict | When |
|---|---|
| `pass`, `unchanged` | at least one key report (a 0x11 report with a key bit set) and no volume or mute change event |
| `pass`, `changes` | at least one key report and at least one volume or mute change event |
| `fail` | `unchanged` with a change event, or `changes` with none |
| `inconclusive` ("cannot judge", never a pass, never a fail) | no key report arrived; or the device has neither a software volume nor a mute (or there is no output device); or the volume was at its limit in the key's direction at Go (volume down at 0, volume up at 1.0; a mute key has no limit); or the default output device changed during the span |

The pad part of the step is judged as usual. Folded together: pad pass and volume pass is `pass`; pad pass and volume
`inconclusive` makes the step `inconclusive` (`cannot judge the volume: ...`); a failure on either side is `fail` and
a pad failure is never hidden by a volume that could not be judged.

### Held steps

The window opens on the first frame where the control is active (trigger above 5 %, button bit set). From then on the
pad item must stay held with no sample below: a trigger at or above `minLevel`, the button bit set, the hat at the
direction. Every held-to-released transition is a drop, and a report that puts everything at neutral is one. The item
must be held within 2 s of the window start (the pull is still on its way when the window opens). Pass = `held.drops`
0 and held at the end of the window. Only the window is judged; the release tail after it is where the owner lets go.
Metric values: `held.minLevel` (lowest trigger value once it had been all the way down), `held.drops`,
`held.padReports`, `held.ms`; with actions also `held.handOvers` and `held.handOversConfirmed`; with `expect.releases`
also `held.released`.

A held step may name several `controls` (for example `["g1","y"]`): the window opens on the first frame where **any** of
them is active, and `expect.item` names the one pad item that has to stay held.

`expect.releases` (held steps only) makes a hand-over part of the pass: every listed control (each must be one of the
step's `controls`) has to be seen **active and then released** while the item stays held. "Active" is
`ControlMapping.isActive(control, frame)` on the receiver frames (the physical key, whatever it is mapped to), so it is
independent of what the pad shows. The control counts as held at the moment the item first becomes held (or when it is
next seen active), and its release is the first receiver frame after that without it; a release before the item was held,
or after the window's end (in the release tail), does not count. The item must still stay held for the whole window as
for any held step, so a template can say "hold G1 (sent to Y), also hold Y, let go of G1, Y must still be down" and cannot
pass unless G1 really was let go. A listed control that was never let go fails the attempt with a plain reason (`G1 was
never let go while Y stayed held`; `G1 was never seen pressed while Y stayed held` when it was never active). Without any
receiver frames for the window the attempt is `inconclusive` (`cannot tell when G1 was let go: no receiver frames`), never
a pass. Once every listed control has been let go and the item stayed held for 0.5 s more, the owner letting go of everything before the window runs out ends the step and is not a drop; this is read from the receiver (no control of the step is down in the last frame before the pad dropped the item), so a pad that drops the item while a button is still down stays a failure.

Without `actions` the window runs the full `seconds` and never ends early. With `toggleInputPath` actions the window
ends 1.5 s after the last action has completed (`count` × `intervalMs`; `seconds` is not used then, and a warning says so
when it is shorter): one path write at the window start and then one per `intervalMs`, cycling through `values`. Several
actions run one after the other. A `pathEvents` entry with `wrote` records each write; the tap-status changes that follow
are recorded as usual, and the "armed changed during the step" invalidation is off for such a step. A hand-over counts as
confirmed when the engine is seen armed as the value asks (`inert` for engine, `live` for driver, `shadow`) before the
next write. When the hand-overs are over (and on Pause, Back or Skip) the path is written back to what the pass tests;
the run's final restore puts the original keys back as always.

### `paths` (multi-run)

With `paths`, the target control is read-only ("Runs on: Engine → Driver LIVE"). The app runs the whole step list once
per entry. Between passes it switches the input path, waits for it to be confirmed (up to 10 s), shows "Switching…
hands off", then continues. Back never crosses a pass boundary; Stop ends the run with no further passes. The result is
one report; each step's `effectivePath` tells which pass produced it. The In-app target refuses a `paths` template.

### Validation messages

Errors keep Start disabled; warnings let the run proceed with the value clamped. Messages are shown in the hint, in the
style `<id>.json step <n>: ...`:

- `id "X" may only use lowercase letters, digits and dashes` / `version must be 1 or more` / `has no steps`
- `paths is empty (leave it out to run on the chosen target)` / `paths value "X" is not engine, shadow or driver`
- `step n: has no id` / `duplicate step id "X" (also step m)` / `unknown kind "X"`
- `step n: a rest step takes no controls` / `needs at least one control` / `unknown control X`
- `step n: a stick step does not fit control X (a button)`
- `step n: unknown control X in requires`
- `step n: requires names unknown output "X" (use a pad output such as y or dpad_up, nothing, or built_in)` (values are
  lowercase and case-sensitive) / `requires built_in for X, but built_in is valid only for g2, g3, g4 and the paddle and SAX keys` /
  `requires names X, which has no output that can be remapped` (`built_in` is valid for g2, g3, g4 and the six paddle and SAX keys)
- `step n: expect names unknown button "X"` / `unknown hat direction "X"`
- `step n: expect times T must be 1 or more` / `expect flicks F must be 1 or more` / `expect flicks only applies to stick steps`
- `step n: expect volume "X" must be "unchanged" or "changes"` / `expect volume only applies to digital steps`
- `step n: expect builtInEcho only applies to digital steps` / `expect builtInEcho needs exactly one control, and it must be a paddle or SAX key`
- `step n: expect background only applies to digital, trigger and held steps` / `expect background names X, which is not one of the step's controls (the control that is held first has to be one of them, or the step never starts)`
- `step n: expect profileBack only applies to digital steps`
- `step n: expect releases only applies to held steps` / `expect releases names X, which is not one of the step's controls`
- `step n: toggleInputPath value "X" is not engine, shadow or driver` / `toggleInputPath needs values, a count of 1 or more and an intervalMs of 1 or more`
- controller ops, asks and the power step (see "Controller ops, questions and the power step"): `step n: controller op k: unknown op "X"` /
  `lights led L must be 0…N` / `colour "X" is not #rrggbb` / `lights needs either all, or led with color` / `lights takes either all, or led with color (and others)` /
  `keysToApp` or `keysToController names X, which is not in the controller's key table` / `keysToApp needs controls` (the same for `keysToController`) / `heartbeat needs on (true or false)` /
  `lights comes before any softwareMode op (add expectRefusal if the refusal is the point)` /
  `softwareMode changes the controller, so an ask step with consent: true must come in an earlier step` /
  `this device has no lights channel (no key table) in its hardware description`
- `step n: an ask step takes no controls` / `a power step takes no controls` / `an ask step needs expect choices (a list of answers, or "lights")` /
  `expect choices "X" must be a list of answers or "lights"` / `expect choices needs at least one answer, none of them empty` /
  `the consent ask has its own answers (Go on, Stop); leave expect choices out` / `consent only applies to ask steps` / `expect choices only applies to ask steps`
- `<id>.json: a template with controller ops runs once, on the chosen target (leave paths out)`
- warnings: `seconds S is outside 1...120, using U` (1...600 for an ask step), `readySeconds ...`, `releaseSeconds ...`

### Example

```json
{
  "schema": 1,
  "id": "lb-lt-both-paths",
  "version": 1,
  "title": "LB and LT on Engine, then Driver LIVE",
  "notes": "Quick path comparison for the left shoulder. Run it, then compare two passes with dev-run-compare.py.",
  "paths": ["engine", "driver"],
  "steps": [
    {
      "id": "rest",
      "kind": "rest",
      "title": "Hands off everything",
      "detail": "Put the controller down. The pad has to stay completely still.",
      "seconds": 3
    },
    {
      "id": "lt",
      "kind": "trigger",
      "controls": ["lt"],
      "title": "Pull LT fully, then let go",
      "seconds": 3,
      "releaseSeconds": 0.5,
      "expect": { "peak": 0.9, "release": 0.05 }
    },
    {
      "id": "lb",
      "kind": "digital",
      "controls": ["lb"],
      "title": "Press LB twice",
      "detail": "Press it, let go, press it again, let go.",
      "expect": { "times": 2 }
    },
    {
      "id": "g1-as-y",
      "kind": "digital",
      "controls": ["g1"],
      "title": "Press G1",
      "requires": { "mapping": { "g1": "y" } },
      "expect": { "items": { "buttons": ["Y"] } }
    }
  ]
}
```

A complete real template is `Sources/GDHub/Resources/dev-script-full.json`.

### Recording the receiver (`record` steps, `recordReceiver`)

Added for the paddle and SAX survey (remap step 2). A **`record`** step has no verdict: it stores what the receiver sends
and its verdict is `recorded` (the table says "recorded", in grey, and the chip is a grey number). A step of any kind in a template with
`"recordReceiver": true` stores the same data and is judged as usual; a `record` step stores it whatever the template says.

- The window opens on the first receiver report where **any** listed control is active, with today's "no movement within
  5 s of Go" failure when none is. A paddle or SAX key counts as active by the **fixed table of extra bits** (outer right 1,
  inner right 2, inner left 4, outer left 8, SAX left 16, SAX right 32), not by what the mapping stores, so the survey
  that checks the table can still start when a stored bit is wrong. Every other control is read the way the mapping reads it.
- It ends early once **all** of these hold: every listed control has gone down and up during the window; the total of the
  controls' presses reaches `expect.rises` (absent = no count condition); and the receiver's non-stick bytes (9 to 15)
  have equalled the report at Go for 350 ms, so a late echo release is still seen. `seconds` stays the upper limit.
- `expect.rises` is for record steps only and must be 1 or more.
- **A software event opens the window too.** Once a key has been handed to the app (`keysToApp`), its press no longer appears
  in report 0x06; it arrives only as a software event (input report 0x03, `03 01 02 <u32 little-endian mask>`, bit n = the key
  table's index n; see "Software events and consumer reports" below). A rising bit of a listed control (the control's index is
  `keyTable.keys` of the device's hardware description, so no control id or index is in the runner) opens the window exactly as a
  receiver report would, and counts as a press of that control; a falling bit is its release. The runner remembers the last mask
  over the whole run, so a key already held when a step begins is not a rise. Where both arrive (software mode, key not handed
  over: the report first, the event 30 to 60 ms later) two rises of the same control less than **150 ms** apart, in either order,
  are **one** press. Only `record` steps use the events for presses; `digital` steps and the others still count receiver
  reports only. An attempt whose window was opened by a software event has `pressSource: "softwareEvent"`; it is absent when a
  receiver report opened it (every report from before).
- **A press that may show nowhere (`expect.noPressSeconds`).** A record step with `expect.noPressSeconds` (record steps only, 1 to
  120) has a time limit before the press: when neither a receiver report nor a software event has shown a press that many
  seconds after Go, the step ends by itself and the run goes on. Its verdict is `recorded` with the words "No press reached the
  app in 10 s." (also in `metrics.detail`), the attempt has `timedOut: true` and no window (`windowStartNs` is the Go,
  `windowEndNs` the moment it gave up; `receiver` keeps what the receiver showed meanwhile). It is a result, not a failure and
  not a skip. A press that comes in time opens the window as always and the limit no longer applies. Absent = the step waits
  for the press for as long as the owner takes (Skip is there). The step's text says so: "If nothing happens, wait: this step
  moves on by itself after 10 s."
- No verdict means no pad judging either: the pad reader, the entry state and the pad's report count do not matter.

What is stored (per attempt, next to `raw`): `receiver` = `[{n, t, hex}]` and, when some did not fit, `receiverDropped`.
Both keys are absent for a step that does not record.

| Key | Meaning |
|---|---|
| `n` | Index of the report: every report 0x06 the app received since the run started, counted from 1. |
| `t` | Milliseconds from the step's window start (negative before it; from the step's start when the window never opened). |
| `hex` | The 16 bytes of the report, space-separated lowercase hex, report ID first (`06 00 00 ...`), sticks included. |

A report is stored when its non-stick bytes (9 to 15: triggers, hat, buttons, extra bits) differ from the report before,
and always for the first report of the step, which is the baseline. The reports in between are equal to the one before the
gap. At most **4000** are kept per step; `receiverDropped` counts the ones left out. The reports start at the step's start
(the ready phase included), so an echo that comes a report before its bit is still in the file. `scripts/tools/echo-survey.py`
reads these files.

### Controller ops, questions and the power step (`controller`, kinds `ask` and `power`)

Added for the controller tests (`docs/plans/controller-tests-plan.md`, K2). A template can ask the controller's own channel for
named things (software mode, its lights, which keys go to the app), ask the owner a question, and ask the owner to switch the
controller off and on. The hardware numbers (targets, the mode property, the number of LEDs, the key table) come from the
device's hardware description (`Resources/envision-pro-hardware.json`) and its lights description; **a template never carries
bytes**, and another device brings its own files.

**The `controller` field** is a list of ops, done in order at the step's start, before its ready phase, through the takeover
guard (`ControllerTakeover`). Each is `{"op": …}` with the keys of that op; any op may carry `"expectRefusal": true`.

| `op` | Keys | What it does |
|---|---|---|
| `softwareMode` | | Puts the controller in software mode (it hands its lights and keys to the app) and starts the keep-alive. |
| `lights` | `led`, `color`, `others?` **or** `all` | `led` (0…leds-1) in `color` (`#rrggbb`), every other LED in `others` (dark when left out); or every LED in `all`. A channel below the description's `minValue` is raised to it. Needs `softwareMode` before it. |
| `keysToApp` | `controls` | Hands these keys (layout control ids from the description's key table) to the app: their bytes in the key table become the description's `toApp` (0). Needs `softwareMode` before it and an accepted `readKeyTable` first (see "The key table" below). |
| `keysToController` | `controls` | The other way: the named keys' bytes become the description's `keep` (1), "the controller keeps the key's own job". Same rules as `keysToApp`. A key that already holds 1 is written as 1 again, so on a controller whose table says 0 for G2 to G4 it changes them to 1 (H5). |
| `heartbeat` | `on` | Turns the keep-alive off or on (it runs only in software mode). |
| `quiet` | `on` | Pauses (or resumes) the app's own periodic battery and profile reads. |
| `readKeyTable`, `readMode`, `readProfile` | | Reads. The first `readKeyTable` of a run sets the run's copy of the table (when the reading is accepted); later ones are recorded, never adopted. |
| `restore` | `keepLights?` | The converging restore, as an op (the run goes on afterwards). With `"keepLights": true` it does everything the plain restore does (the mode back to the controller's own, the key table back exactly as read, every other handle closed) **except closing the lighting handle**: the guard forgets that handle, so the controller no longer counts as changed (`controllerChanged` false, the in-flight file goes), and the read-back says "lights handle left open" (or "no lights handle was open"). The handle stays open on the controller until the next `restore` without `keepLights` closes it ("lights handle closed (left open before)"; a power cycle makes the controller forget it). Without the key the op is exactly the old one. |
| `lightRewrite` | `seconds` | While software mode is held, sends the lease's last `lights` colours again every `seconds` (1…60; 0 or absent turns it off) on a timer like the keep-alive's (it does not make the controller busy). It stops when software mode ends, on a `restore` and when the lease ends. A new `lights` op changes what is sent again; `lightRewrite` before any `lights` is accepted and sends nothing until one comes. The op's record says "every 12 s" (or "off"); the lease counts rewrites and refusals (a refusal is a status other than 0, or no answer), and **the next op's record, or the `lightRewrite` off op's, carries them in its `note`**: "12 rewrites, 0 refused" (since the last time they were told; joined with the op's own note by "; "). |

`lights`, `keysToApp`, `keysToController`, `lightRewrite` and `softwareMode` **change the controller**. An op that had to be accepted (every op except the three
reads) and was refused or not answered **fails the step** (`the controller did not accept: lights (status 9)`) and the run
restores and ends (incomplete); the ops after it are not tried. With `expectRefusal` the status is recorded and the step goes
on. A read that is refused is recorded as the finding it is; it never fails a step. `lights`, `keysToApp` or `keysToController`
before a `softwareMode` op earlier in the template is a validation error unless the op itself has `expectRefusal` (asking for a light
in hardware mode, to see the refusal). A template with controller ops has no `paths`.

**The key table (no fallback writes).** The controller's table is 32 bytes; the description names the bytes of the keys (`keys`)
and the two values (`keep` 1, `toApp` 0) and **nothing else**: there are no fixed bytes and no default table. A reading is
**accepted** when it has the table's length and every byte is `keep` or `toApp` (0 or 1); no byte has to hold a given value.
The owner's controller reads `00 01×14 00 01×8 00 00 00×5 01` (byte 0 is 0, the unused bytes 15 and 25 are 0, Power 24 is 0,
G1 to G5 are 0, Profile is 1) and is accepted as it is. The first `readKeyTable` of a run sets the run's copy, and only an
accepted reading is a copy. `keysToApp` and `keysToController` write that copy with the named keys' bytes changed and **no
other byte touched** (byte 0 stays 0). They are refused (status -5, note "the key table could not be read, so nothing is handed
over") unless this run's copy was read and accepted; a first read that was not accepted leaves no copy for the whole run and a
later good read is not adopted. The restore writes the copy back only when it was a real reading (`keyTableCopyRead` true in the
in-flight file); with no accepted copy the table was never written, so there is nothing to put back.

**The consent rule.** Before the first op that changes the controller, an earlier step must be an `ask` with `"consent": true`
(validation refuses the template otherwise, built-in or local). Its answers are always **Go on** and **Stop**; it takes no
`expect.choices`. Only "Go on" lets the run change the controller: the run core never hands such an op out before it, and the
lease refuses it too. Stop, Esc, Skip (→) on that question, its time running out, or the run ending there end the run with
nothing written. A template with controller ops cannot start while any of its steps has an unmet `requires.mapping` (the bar
names the control). Pause is not offered while ops are in flight, on a question or on the power step.

**Back (←) is always there**, also in a run with controller ops. On a question, on the power step and at the start of a step it
goes to the previous step (late in a window it redoes the step, as for any template; with no step before it, it redoes the
step it is on). The answer or recording given the first time stays in `attempts`, marked `superseded`, and the step is judged on
its last attempt. **Consent already given stays given** (the writes have happened): going back to the consent ask asks it again,
"Go on" carries on, and "Stop" (or Skip, Esc) there ends the run with the usual restore (its note says the controller is given
back, not "nothing was written"). Back never goes to a step before one whose `restore` op has run (the controller is back in its
own mode there); on that step it redoes the step. **Back is ignored while a step's ops are in flight** (they cannot be recalled;
press it again once the question or the step is on screen) and while the controller is being put back.

**What Back does with the controller.** Before the controller has been changed in the run (no op that changes it has been handed
out since the start or since the last `restore`), the step Back lands on does its own ops again, as before (they are idempotent:
the same reads, the same mode, the same lights, the same key bytes; a second `readKeyTable` is recorded and never adopted).
**After a change, Back puts the controller back as the landed step first had it:** the step is entered with the ops
`restore`, then the ops of every step that is not skipped from the last restore point (the step whose `restore` ran, else the
first step) up to the step before it, in order (their own `restore` ops left out), then its own ops. A step without ops adds
nothing; the ops before the consent ask are reads, so doing them again is harmless; the consent stays given. The landed step
may be the consent ask or a question without ops: it then starts with the restore alone. Landing on the step whose own ops
include `restore` needs no extra restore. A refused or unanswered op of such an entry ends the step and the run exactly as a
refused op of a normal entry does (the attempt says which op). The power step landed on this way runs these ops first and only
then suspends the guard and waits for the off and on. "Restart step" (Back late in a window, or with no step before) keeps the
step's own ops only. The attempt that ran with such an entry has `afterBackRestore: true` and its `controller` records start with
the `restore` and the replayed ops; the report's `notes` say once per Back: "The owner went back to step X after the controller
had been changed; the controller was put back and the earlier steps' changes were made again before X ran." The reader tool marks
these attempts "(after Back: controller put back first)". Going forward again, every step has only its own ops.

**The restore.** When the run ends (complete, Stop, an error) and an op was handed to the controller, the run gives the
controller back its own settings (read the mode, write the key table back if this run wrote it, close what this run opened,
hardware mode, read back), and **the report is written after the restore result** (or after 10 s, with `restore.ok` false). A
run that ends because the guard gave the controller back for another reason (the controller was switched off and on outside a
power step, the Mac slept, Controller > Give the controller back its own settings, Cmd-Q) ends there, incomplete, with the
reason in `notes`; it is never resumed. Cmd-Q writes the report synchronously with the restore result it has. **The profile left
behind:** when a run (complete, stopped, failed, quit) knew the slot it began on (`header.profileAtStart`) and the last slot
reading differs from it, `notes` gets "The controller is on Blue now; it began on Green. Press Profile until it is Green again."
(slot names from the lights description, the button's word from the layout) and the end-of-run hint shows the same sentence; no
reading, an unknown start or the same slot gives no note. When the run had
opened the lighting handle, the restore's note adds that the controller shows its own rainbow until Profile is pressed once
round (3 presses); a restore without lights keeps its note as it is.

**`ask` steps.** `title` is the question (the placeholders `{profileStart}` and `{profileCycle}` are filled as in a
`profileBack` step; without a start slot they read "the colour it had when the run began"). `expect.choices` is a list of
words, one button each, or the word `"lights"`: the names of the lights the controller really has (`onDevice` in the lights
description, so not the Mute light), then "Nothing lit", "More than one", "Somewhere else". There is no capture window, no
ready gate and no hands-still check; the controller going off does not pause it. Optional `seconds` (1…600) makes it a **timed
question**: the ring counts down, and the step records the click time or, when the time runs out, `timedOut: true`
("no change in N s"). Verdict `recorded`. The attempt stores `answer`, `answeredMs` (from the question to the click) and, for a
timed question that ran out, `timedOut: true` and no `answer`. A step may have both `controller` ops and be an ask: the ops
run first.

**`power` steps.** "Switch the controller off, then on": no controls, no ready gate, exempt from the controller-off pause. It
ends when the run has seen the controller inactive and then active again (verdict `recorded`, "the controller went off and
came back after N s"), after 120 s at most (or `seconds`, if less): then `inconclusive`, "the controller was not switched off
and on". While it runs the guard does not restore on the power cycle, and nothing is left queued when it ends.

**What an attempt stores:** `controller` = `[{op, hex, status, tMs, value?, raw?, accepted?, note?}]` for a step with ops:
`hex` the frames sent (` | ` between frames), `status` the controller's (0 accepted, a positive one a refusal, -1 no answer, -2
nothing sent, -3 no consent, -4 the run no longer held the controller, -5 not doable as asked), `tMs` ms since the run took
hold of the controller, `value` a property read (`readMode`: 1 hardware, 2 software; `readProfile`: the slot), `raw` the raw
replies worth keeping (the key table's probe and read), `accepted` whether a key-table reading passed the acceptance rule
(32 bytes, every byte 0 or 1), `note` words. Also `answer`, `answeredMs`, `timedOut` (asks), and `afterBackRestore` (true when the attempt ran after a Back that restored first: see "Back (←) is always there").

**What the header gains** (only in a run with controller ops; both keys are absent from every other report):
`controllerChanged` (true when a change was made and the restore was not confirmed: the controller may still be changed) and
`restore` = `{ok, readBack, note}` (`readBack` says what the read-back saw, "mode: the controller's own", "key table: as it
was"; a run that sent nothing says "nothing was sent to the controller"). The schema stays 1; `scripts/tools/controller-tests.py`
prints both and the ops, answers and recordings per step.

### Software events and consumer reports on steps that record the receiver

A step that records the receiver (a `record` step, or any step of a template with `recordReceiver`) also stores, per attempt,
`softwareEvents` = `[{t, hex}]` (the input reports **0x03** of the control interface that are not answers to a request, for
example the press of a key handed to the app) and `consumer` = `[{t, hex}]` (the reports **0x11** of the Consumer interface:
the volume keys, which are now read for these templates and not only for steps with `expect.volume`). `t` is milliseconds from
the step's window start (from the step's start when it had no window, negative before the window), like `receiver`; `hex`
is the report with its ID byte. At most 4000 of each are kept per step; `softwareEventsDropped` and `consumerDropped` count
the rest. The keys are absent when none arrived (the step's `receiver` key says it recorded). Both are only observed; the
app asks nothing for them.

### Paddles, SAX keys and the hiding check (remap step 2)

A remapped paddle or SAX key sends only its pick; the button the controller adds for it (its **echo**) is hidden by
`EchoFilter`. The runner steps that filter on **every receiver report of the run** (the run-long filter, with the
mapping the run started with), so the reference, the window of a step and the hiding check all see the report the pad is
meant to show: a step on D-pad right does not open on a hidden paddle's D-pad right, and the reference counts no echo edge.
`record` steps and the receiver recording keep the report as the controller sent it.

- **Expectations of the six keys.** A remapped one expects its pick whatever echo is stored (its press is its identity bit
  alone). One left on Controller's profile resolves to the `builtInEcho` rule in every template.
- `expect.builtInEcho` (digital, one control, one of the six): exactly one pad item (a button, a D-pad direction or a
  trigger pull) comes with each press, the same item every press, whichever the profile gives; the attempt's `echoItem`
  names it and the Seen column says `Saw D-pad down on each press (2 presses, one item per press)`. A step with no
  `expect.items` on one of the six left on Controller's profile takes the rule without saying so (rows 1 and 4). A key for
  which the controller sent no button reads `cannot judge: the controller sent no button for this key` (verdict
  `inconclusive`, label "Cannot judge"), never a failure.
- `expect.background` (control ids from the step's `controls`): controls pressed first and let go last while the others
  are pressed ("hold A, press SAX left"). What each sends to the pad (worked out from the mapping) is left out of
  "unexpected change", and per item B: it is not set at the window start and comes up exactly once, before the first rise of
  every expected item, or is set there with no rise; it does not fall before the last fall of every expected item. Fail
  messages: `A dropped while View was being pressed (fell 2 times before the last View release)`, `A came up after View`,
  `A went down 2 times (needs 1)`. Pressing the held control first is what the step's instruction says; the early end of the
  step counts only the presses of the other controls.
- **The hiding verdict**, for a step with a remapped key among its controls in a template with `recordReceiver`. It does not
  change the verdict (a leaked echo is already "unexpected change" on the pad); it says how much a pass proves. Per press the
  attempt keeps `hiding.presses[]` = `{control, press (receiver report index), item, found, result, reason}`: `item` is what
  the run's filter read for the key (`seen` when it came on with the press, `confirmed` when it was already on and the report
  agreed, `other` when the press showed another item than the stored one, `unconfirmed` when neither). `result`:
  - `cannot judge` when the press was `unconfirmed`: `the controller's button for this key was not seen at its press (it sent none or several)`;
  - `cannot judge` when the item is what the step expects, a background item, or the button pressed during the hold: `the controller's current profile sends A for this key`;
  - `not exercised` when the raw reports never set the item from the press report to the last report before the key was let
    go (a direction counts on its diagonals), for example because the controller cancelled it against a held opposite
    direction: `the controller sent no D-pad right during the hold`;
  - `hidden` otherwise: the item reached the receiver and never the pad.
  A key is conclusive with one `hidden` press; `hiding.conclusive` is true when every remapped key of the step is, and
  `hiding.line` is the sentence the table shows: `controller's own button hidden: pass (D-pad right seen on the receiver,
  never on the pad)` (with a recovered direction: `... (D-pad right was seen on the receiver before D-pad left; the pad
  showed D-pad left while the controller sent no direction)`), `... cannot judge: ...`, `... not exercised (...)`. The line is
  also appended to the step's `detail`. In the app a pass with a non-conclusive hiding verdict has an amber chip, and the
  line is the tooltip of the Result cell.
- **Echo counters** of the run's own filter, before and after each step (only when the mapping hides a key), in
  `metrics.values`: `echo.hiddenFramesBefore/After` (receiver reports the filter changed), `echo.recoveredFramesBefore/After`
  (a direction the pad shows and the report did not), `echo.otherBefore/After` (presses that showed another item than the
  stored one), `echo.unconfirmedBefore/After` (presses it could not read) and `echo.validBefore/After` (1 once it has seen a
  report). They are cumulative over the run. The Driver's own counters (`echoValid`, `echoHiddenFrames` ...) come with the
  driver update.

### The Profile step and the light colour (`expect.profileBack`)

Each press of Profile steps the controller's onboard profile (and its light) through blue, red, green. `expect.profileBack:
true` (digital steps only) makes a step "press Profile until the light is the colour it had when the run began". The app
does not ask the controller for it itself: it listens to the profile slot the app already reads (on activation, every
60 s, and about 0.25 s and 1 s after a Profile release) and hands every reading, also a repeat of the same value, to the
run with the time it arrived.

- **Placeholders.** The step's `title` and `detail` may carry `{profileStart}` (the name of the slot the run began on, as the
  lights description writes it: `Green`) and `{profileCycle}` (the slots' names, lower case, in the order Profile steps
  through them, starting after the start slot and ending on it: `blue, red, green`). The bundled file keeps them literally
  (the drift test compares generated and bundled templates); the run fills them when it starts, so the screen, the chips and
  the result table show the filled words. The report's template hash is of the template with the placeholders.
- **End rule.** The step ends when at least one Profile press has come down and a slot reading equal to the run's start slot
  (`header.profileAtStart`) has arrived after the last press, the button is up and has been at rest for 350 ms (this replaces
  the press count and the judge-passes early end of other digital steps). A reading of the start slot from before the last
  press does not count; a new press clears it. It passes when the pad stayed quiet (the usual judge for a step that expects
  nothing); the detail adds `The light is green again after 3 presses.` The window is `seconds` (10) as for every step: when
  the time is up with the pad quiet but the colour not back, the verdict is `inconclusive` (`the light did not come back to
  green (last reading: blue) after 1 press`); a pad that moved still fails as usual.
- **No start slot** (the app had no reading when the run began, a slot outside the description, or a device without a
  profile description): the step becomes "Press Profile twice" with the usual end (two presses, pad quiet), its detail says
  `The light colour could not be checked on this run (the controller's profile was not read before it began)`, and so does
  the attempt's detail.
- **Which button.** The id of the Profile button comes from the lights description (`profile.button`), not from code:
  the Full check puts that button last and gives it this step; a description without a profile has no such step.

### Listening templates (`device`, `match`, kind `listen`, `expect.learnNoise`)

A **listening template** is for a controller GDHub cannot decode yet. It carries a `match` block and a `device`, and it only listens:
GDHub opens the listed HID interfaces read-only, sends nothing to the controller, takes no engine lease, switches no input path (a run
records `requestedPath: "none"`) and decodes nothing. Its steps are `ask` and `listen` only, take no `controls` (they name controls in
words), and have no `controller` ops and no `paths`. The model is in `Sources/GDHub/Developer/DevModel.swift` and `DevListening.swift`.

| Field | Meaning |
|---|---|
| `device` | A `DeviceRegistry` id of one concrete controller (`omega`). `any` and an absent `device` are refused for a listening template. |
| `match.vendorId` | The USB vendor id to read, a hex string (`"0x1b1c"`) or an integer. |
| `match.productIds` | The products of that vendor to read, hex strings or integers; at least one. A receiver that comes back as another product (a boot or update identity) is only read if that product is listed. |
| `match.usagePages` | Optional: only HID interfaces with one of these usage pages are read. Absent = every interface of the listed products; an empty list is refused. |
| `match.usbInterfaces` | Optional: USB interfaces of the listed products that the run may open and read, each `{ "class", "subclass", "protocol" }` (integers or hex strings, written as hex: `"0xff"`, `"0x5d"`, `"0x01"`). See "USB interfaces" below. Absent = HID interfaces only, as before; an empty list opens nothing. Left out of the file when absent. |
| `watchAudio` | Optional, listening templates only (any other template with it is refused). `true` = the run also watches, read only, the Mac's sound devices and records every change (see "The sound watch" below). Left out of the file when absent, so every other template keeps its bytes. |
| `watchUSBHolders` | Optional, listening templates only (any other template with it is refused; an empty list is refused). A list of USB interface class triples, each `{ "class", "subclass", "protocol" }` written like `match.usbInterfaces` (`"0xff"`, `"0x5d"`, `"0x01"`). The run records, at the start and at the end of every step, who holds each USB interface of the matched devices (the products in `match`) that has one of these triples (see "Who holds an interface" below). It reads the registry only: nothing is opened, so a template that wants to know who else opens an interface lists it here and **not** in `match.usbInterfaces` (a listed interface is held by GDHub's own tap). Left out of the file when absent, so every other template keeps its bytes. |

Ids are written as hex strings of at least four digits (`0x3a29`) and must lie between 0 and 0xffff. No id is in the code: a listening
row for a third controller is new data.

A **`listen` step** records the raw reports of every read interface for `seconds` (range 1...120, default 10) and judges nothing: its
verdict is always `recorded`, with a line such as `1 press, 14 bytes changed besides presses, 250 reports/s`. The window opens when
reports flow. A press is a change of a press-class bit, classified from the interface's own report descriptor: a one-bit data field of any
usage page (buttons, a vendor page's bits) and the hat switch; everything else is motion or noise, and constants are ignored.
`expect.noPressSeconds` ends the step by itself when no press showed in that long (a finding, not a failure). **`expect.learnNoise`**
(`true`, listen steps only) makes the step a "hands still" step: every bit that changes while it runs is added to the run's noise mask
(one per interface and report id), and later steps do not count those bits as presses. `ask` steps of a listening run record the stream
too, so what the controller did while the owner thought is kept.

Excerpt of the fixture's template (the run in "Listening runs" came from steps like these):

```json
{ "id": "listen-sample", "device": "omega",
  "match": { "vendorId": "0x1b1c", "productIds": ["0x3a29", "0x3a2a"], "usagePages": ["0x0001", "0xff42"] },
  "steps": [
    { "id": "still", "kind": "listen", "title": "Hands off, hold still", "seconds": 1, "expect": { "learnNoise": true } },
    { "id": "press-cross", "kind": "listen", "title": "Press \u2715 once", "seconds": 2 },
    { "id": "light", "kind": "ask", "title": "What did the light do?",
      "expect": { "choices": ["Nothing changed", "It blinked", "Something else", "Not sure"] } } ] }
```

**USB interfaces (`match.usbInterfaces`).** The HID tap only sees HID interfaces. A game pad that speaks the Xbox protocol ("XInput": interface
class 255, subclass 93, protocol 1, two endpoints) has no HID descriptor and, on a Mac, no driver, so the tap cannot hear it. A template that
lists such an interface in `match.usbInterfaces` makes the run also open that interface and read it. This is the one place where a listening run
takes an interface instead of sharing it, so it is as narrow as it can be (`Sources/GDHub/Developer/DevUSBInterfaceTap.swift`; the source scans
in `ListeningSafetyTests` pin every point):

- the devices are found as the USB watcher finds them (a vendor match on the USB host devices, the products filtered by `match.productIds`),
  arrivals and departures included; each interface below such a device whose class, subclass and protocol equal an entry of the list is a candidate;
- a candidate with anything below it in the registry (a driver, or another program's connection) is **not opened**: the run's `notes` say
  `USB interface 5 (class 255/93/1) of 1B1C:3A2A is held by another driver or program (…); it was not opened.`;
- it is opened with `IOUSBHostInterface` and no options (no capture of the device, no takeover), on a queue of its own. If that fails (somebody holds
  it, the system refuses) the error text goes into the run's `notes` (`… could not be opened: …`) and the run goes on;
- only the interface's **interrupt IN endpoint** is read: the first endpoint whose address has bit 7 set and whose transfer type is interrupt. An
  interface without one is closed again at once (a note says so). A pipe is asked for that address only, never for an OUT endpoint, and the read
  buffer is the interface's own (`ioData(withCapacity:)`). Reads are queued with a completion timeout of 0 and re-queued on each completion;
- nothing is sent: no write to any endpoint, no control request, no configuration change, no restart of the device;
- everything is closed when the run ends, at Stop, at termination and when Developer mode is switched off (destroying the interface also ends
  its pending read). A device that goes away closes its interface (`interfaceEvents` has the `detached`); one that comes back is opened again.

Each packet is delivered like a HID report: `src` is the run's number for the interface (these numbers start at 1000, apart from the HID tap's),
`id` is 0, `hex` is the packet as it came, and the time is the kernel clock at the completion. The first packet comes after the interface's
`attached` event. The header describes the interface with `usbInterface` (below) and no `descriptor`.

**The Xbox-protocol packet.** An interface of class triple 255/93/1 is classified from the published packet layout, as a table (the run supplies it
where a HID interface would have a report descriptor; `HIDReportDescriptor.xinput` and `scripts/tools/hid_descriptor.py` hold the same table):

| Bytes | Content | Class |
|---|---|---|
| 0, 1 | message type (0 = input), length | neither (a change counts as motion) |
| 2, bits 0–7 | `D-pad up`, `D-pad down`, `D-pad left`, `D-pad right`, `Start`, `Back`, `LS`, `RS` | press |
| 3, bits 0–7 | `LB`, `RB`, `Guide`, `unused bit 3 of byte 3`, `A`, `B`, `X`, `Y` | press |
| 4, 5 | `LT`, `RT` (0 to 255) | motion |
| 6–13 | `LX`, `LY`, `RX`, `RY`, each a little-endian signed 16-bit value | motion |
| 14 and after | unknown extra bytes: every bit is a press, named `extra byte N bit M` (N the byte number in the packet) | press |

The extra bytes are where a vendor's own keys would show. The noise mask of a `learnNoise` step still removes any of those bits that move by
themselves. The bit names appear in the live line, in `deviceSummary` (byte numbers) and in `raw-survey.py`.

**Who holds an interface (`watchUSBHolders`).** For a game pad that speaks the Xbox protocol (class 255, subclass 93, protocol 1) nothing
in the Mac drives the interface, so the question is which program opens it. At the start and at the end of every step (an ask too) the
run reads, from the registry, the user clients of each USB interface of the matched devices that has a listed class triple, and keeps
the process name of each client's `IOUserClientCreator` (`pid 612, steam_osx` is kept as `steam_osx`: **no pid**, each name once). The
registry read is the one `DevRawTap` and `DevUSBInterfaceTap` already make for the programs that hold a HID interface; nothing is opened,
no service property of the unit is read, and the run never lists a serial. An interface nobody holds has an empty list. The records are in
the step's `usbHolders` (in the table of a step's keys below), and `raw-survey.py` prints them ("interface 5 (255/93/1) of 3a2a held by: steam_osx" or
"held by nobody").

**The sound watch (`watchAudio`).** Some keys of a controller (a headset's volume and mute keys, say) never show in its HID reports and may
act on the Mac's sound instead. A listening run of a template with `"watchAudio": true` therefore also listens, with CoreAudio property
listeners and property reads only (no property of any sound device is ever set; a source scan pins it), to:

- the current default output device and the current default input device;
- every sound device whose name equals or contains the product string of the USB device the run matched (the strings the tap and the USB
  watcher read, learnt as they appear), ignoring case;
- at most 8 devices at once. A device that becomes the default, or appears, during the run is picked up (its values are read at that
  moment); a device is watched until the run ends.

For each watched device it listens to the output and the input volume scalar (the main element, and each channel that has one), the output
and the input mute, and the data source. A notification counts only when the value really changed. Every listener is removed when the run
ends, at Stop and at termination. No feature code names a controller; the watch finds the devices by name.

The names of the devices are the ones the Mac shows; an identifier of the unit is never read, so a report carries none.

### Built-in templates

`full` (version 2: its Profile step is the `profileBack` step above, 10 s), `sticks`, `gkeys` (generated from the layout), `paddles-sax-echo`, `remap-g1-as-y`, `remap-swap-a-b`,
`gkeys-volume`, `t7-rt-hold-toggle`, `t8-latency`, `echo-survey` (picker row 10), `remap-paddles` (row 11) and
`remap-triggers` (row 12), then the controller tests `hw-read` (row 13), `hw-lights` (14), `hw-software-mode` (15),
`hw-profile-to-app` (16), `hw-gkeys-to-app` (17), `hw-after-power-off` (18), `hw-light-rewrite` (19), `hw-every-control` (20) and `hold-check` (21),
appended so rows 1 to 12 keep their numbers. The bundled files are the generator's output (`DevBuiltins.generate`); a unit test fails when they drift, and
`GDHUB_WRITE_DEV_TEMPLATES=1 swift test --filter DevTemplateTests/testWriteBundledTemplates` rewrites them.

**Controller tests, rows 13 to 18** (plan: `docs/plans/controller-tests-plan.md`, K3). All six started as version 1 (H2, H3 and H5 are version 2 after the owner's first runs), have
`recordReceiver: true`, no `paths` and notes that say what is changed and that everything is put back. Every question's
`controller` ops sit on the ask step itself (ops first, then the question). Only `hw-read` writes nothing; the others open
with a consent ask (`consent`), and the run gives the controller back at the end. Read each report with
`python3 scripts/tools/controller-tests.py <run.json>`: the generic per-step dump, then a "what the run found out" block
with the answers to the question (U1-U6) the template exists for.

- **`hw-read`** ("Controller settings: read only (H1)", row 13): one ask step `read` (ops `readMode`, `readKeyTable`; the
  one button "OK"). No consent, nothing to put back. Answers whether the key table can be read (the copy the key tests put
  back): the reader prints the mode, whether the reading was accepted, the table bytes and which are 0.
- **`hw-lights`** ("Controller lights: which LED is which (H2)", row 14): consent; `own-mode-led` (LED 0 white with
  `expectRefusal`, in the controller's own mode; "Did any light on the controller change?": "A light changed" or "Nothing
  changed"); `software-mode` (`softwareMode`, `readMode`; three answers); `led-0` to `led-8` (one LED white, the rest dark;
  "Which light is lit?", nine answers, "all lights off" first: "All lights off", "Light bar", "G2 label", "G3 label", "G4
  label", "Battery bolt", "Profile button", "More than one", "Somewhere else"; the owner's run showed that LED 1 lights the
  whole bar, so the bar's parts are gone); `all-magenta` ("Yes, all of them", "Some of them", "No, the lights are off", "No,
  another colour"); `given-back` (`restore`; "Is the light back to {profileStart}?"; "Yes", "No, a moving rainbow", "No, still magenta", "No, another colour", "It is dark": after the restore the controller plays its own moving rainbow until Profile is pressed once round); `profile-back` (the Full check's Profile step, no ops: press Profile until the light is the start colour again). Version 3. Answers U1 (which LED is which light) and U2 (does a colour need software mode, does the
  profile colour come back). The reader prints the LED map "LED 1 ... LED 9 -> answer" and the `profile-back` verdict and detail (H3 too).
- **`hw-software-mode`** ("Controller software mode: how long it lasts (H3)", row 15, up to about 14 minutes): consent;
  `before-a` and `before-paddle` (record twice each, own mode); `alone` (`softwareMode`, magenta, `heartbeat` off, `quiet` on;
  a timed ask of 600 s with the one button "Now"); `after-alone` (`readMode`, `quiet` off; are the lights magenta: "Yes, magenta", "No, back to its own colour", "No, the lights are
  off");
  `with-keepalive` (software mode again, `heartbeat` on, 180 s); `during-a` and `during-paddle` (record twice each, software
  mode); `given-back` (`restore`; "Yes", "No, a moving rainbow", "No, still magenta", "No, the lights are off", "No, another colour"); `profile-back` (the Full check's Profile step, no ops: the controller shows its own rainbow after the restore until Profile is pressed once round). Version 3. Answers U3 (when software mode ends by itself, with and without the keep-alive) and whether
  software mode changes what A and Paddle outer right send: the reader prints, per recording step, the receiver report count
  and the distinct non-stick bytes (report bytes 9 to 15) so the before and during steps can be compared.
- **`hw-profile-to-app`** ("Controller keys: Profile handed to the app (H4)", row 16): consent; `own-mode-press`
  (`readKeyTable`; record Profile once), `own-mode-light`, `software-press` (`softwareMode`), `software-light`,
  `handed-press` (`keysToApp ["profile"]`; `noPressSeconds` 10: once handed over the press reaches the app only as a software
  event, which opens the window, and a press that shows nowhere ends the step by itself), `handed-light`; each `*-light` step is
  an ask with the op `readProfile` (the slot after that press) and "What did the light do on that press?": "Changed colour",
  "Nothing happened", "Went off", "A moving rainbow", "Something else", "Not sure"; `profile` (the Full check's Profile step with
  the `restore` op: press it until the colour is back). **Version 2** (version 1 had `colour`, "Did the light change colour on
  that last press?", and each press step read the slot of the press before it, so its handed press never started). The reader
  prints, per press, the receiver and software-event counts (or the "No press reached the app" outcome), the slot read after it
  and the owner's answer, and still reads a version 1 report. Answers U4 (does a press still step the onboard profile once the
  key is the app's).
- **`hw-gkeys-to-app`** ("Controller keys: G2, G3, G4 set the other way (H5)", row 17, version 2): on this controller G2 to G4 are
  already 0 in the key table and still send volume and mute, so `keysToApp` would have changed nothing; the test sets them to
  1 instead (`keysToController`). Every step requires G2, G3 and G4 at `built_in` (the run is blocked otherwise); consent (Mac
  sound at about half, not muted); `own-mode-g4` (`readKeyTable`) and `software-g4` (`softwareMode`), G4 twice each, as the
  comparison; `changed-g2` (`keysToController ["g2","g3","g4"]`), `changed-g3`, `changed-g4`, twice each; `sound` (did the Mac's
  sound change); `works-again` (`restore`, then G4 twice as a digital step with `expect.volume: "changes"`). Answers U5 (do
  the controller's volume and mute keys change once the table holds 1): the reader prints, per record step, the consumer (0x11)
  and software-event counts, the sound answer and the works-again verdict.
- **`hw-after-power-off`** ("Controller keys: after switching off (H6)", row 18): consent; `power` (ops `readKeyTable`,
  `softwareMode`, `keysToApp ["profile"]`, then "Switch the controller off, then on"); `after-press` (`readMode`,
  `readKeyTable`; Profile once; `noPressSeconds` 10, since it is not known whether the press shows anywhere after switching
  on); `colour` (`readProfile`; "What did the light do on that press?" with the six answers of H4, version 1 asked "Did the
  light change colour on that press?"); `profile-back` (the Profile step with `restore`). Version 2. Answers U6 (does the key table change survive switching off): the reader prints the power verdict, the mode and
  the key table read after switching on with the Profile byte (index 31; 0 = handed to the app), the colour answer and the
  Profile step's verdict.

**Rows 19 and 20** (plan: `docs/plans/app-profiles-plan.md`, P1; version 1 each, `recordReceiver: true`, no `paths`). Both open with
a consent ask, give the controller back at the end and end with the `profile-back` step, whose detail adds "If it is already
{profileStart}, press nothing: this step moves on by itself after 10 s" (the step cannot tell the colour from the rainbow, so with
no press at all its verdict stays `inconclusive`, "the light did not come back to Green (last reading: Green) after 0 presses"). The `{profileStart}` placeholder is filled in an
ask's answers too.

- **`hw-light-rewrite`** ("Controller lights: how long a colour stays (P1)", row 19, about 6 minutes): consent; `wait-dark` (ops
  `softwareMode`, `heartbeat` on; a timed ask of 40 s: "Press Now when the light goes off"; "Now", "It stayed on"); `one-write`
  (`lights` all #00e5ff; 90 s; "Press Now when the cyan goes off"; "Now", "It never came on"); `every-12`, `every-8`, `every-4`
  (`lights` all amber #ffb000 / blue #0050ff / white #ffffff, then `lightRewrite` with `seconds` 12 / 8 / 4; 60 s each; "Press Now
  if the amber goes off or blinks"; "Now", "It never came on"); `given-back-open` (`lightRewrite` off, `restore` with
  `keepLights`; "What does the light show now?": "Nothing, it is off", "A moving rainbow", "{profileStart}, my colour", "The last
  test colour", "Something else", "Not sure"); `given-back` (`restore`: the earlier give-back left the lights handle open, so this
  one closes it; "And now?", the same six answers); `profile-back` (no ops). The reader prints, per timed question, when the owner pressed Now (seconds after
  the step began, and after software mode began from the ops' `tMs`), the timeout or the other answer; the rewrite and refusal counts
  each period told, with the op that told them; the two give-back answers; the `profile-back` verdict.
- **`hw-every-control`** ("Controller keys: every control in software mode (P1)", row 20): consent; every control once in the
  controller's own mode (`own-<id>`; the first step's op is `readKeyTable`), then once in software mode (`sw-<id>`; the first step's
  ops are `softwareMode` and `keysToController` for G1 to G5, which makes them the controller's own, as the hold would), in the
  order D-pad up, down, left, right; A, B, X, Y; LB, RB; LT, RT; L3, R3; View, Menu; Start; the four paddles (outer left, inner
  left, inner right, outer right); SAX left, SAX right; G1 to G5. Each is a `record` step with `rises` 1 (G4 and G5: 2) and
  `noPressSeconds` 10; `own-g5-answer` and `sw-g5-answer` ask "Did the light or anything else change when you pressed G5?"
  ("Nothing happened", "The light changed", "The light went off", "Something else", "Not sure"); `sw-profile` (Profile once, in
  software mode only, where it does not step the onboard profile); `profile-back` carries the `restore`. The notes say that an
  eco toggle on G5, if there is one, may outlast the restore. The reader prints one line per control (the report 0x06 bytes
  and bits that changed during the press against the step's first stored report, the report ID counted as byte 0, and the
  software-event bits seen, in each mode, or "nothing"), the controls whose report change is gone in software mode, each control's
  software-event bit checked against the hardware description's key table (`FLAG` where the control is not in the table, or its bit
  is not the table's byte; `--hardware PATH` names another description), and the two G5 answers.

**Row 21, `hold-check`** ("GDHub holds the controller (P3)", plan: `docs/plans/app-profiles-plan.md`, P3; version 2, `underHold: true`,
`requires: { "hold": true }`, no `recordReceiver`, no `paths`, no controller ops, no consent ask, no lease: the owner runs it with
"Let GDHub run the controller" on and the bar Green, and the run changes nothing on the controller). Every check is a question, a
judged press or the power step; there is a Back everywhere. About 20 minutes. Steps: `bar-lit` (a timed ask of 120 s: "Press Now if
the bar stops being Green in the next 2 minutes"; "Now", "It is not Green now"); the six paddle and SAX keys once each as digital
steps with the `builtInEcho` rule (`echo-paddle_outer_left`, `echo-paddle_inner_left`, `echo-paddle_inner_right`,
`echo-paddle_outer_right`, `echo-sax_left`, `echo-sax_right`: one pad item per press, whichever the owner's profile gives the key;
the engine composes it for the App path under the hold, so the step reads the same item; no `noPressSeconds`, these must reach the
pad); `volume-g2` and `volume-g3` once and `volume-g4` twice (digital, pad quiet, `expect.volume: "changes"`, `seconds` 6 and
`releaseSeconds` 1 like row 17's `works-again`; each requires G2, G3 and G4 at `built_in`, so a remapped key skips with its
reason); `power` (the run's own "Switch the controller off, then on", no ops, so there is no lease to suspend or restore: the
hold sets up again by itself) and `power-green` ("Is the bar Green again?": "Yes", "No, it is off", "No, a moving rainbow", "No,
another colour", "Not sure"); `sleep` ("Put the Mac to sleep (Apple menu → Sleep), wake it, then press Done"; "Done", "I could
not"; no timer) and `sleep-green` (the same question and answers); `fullscreen` (a timed ask of 600 s: "Open a game or any app in full
screen for 10 minutes", the detail "press Now if the bar went off or changed while you were away, or wait"; "Now", "It went off",
"It changed colour") and `fullscreen-green` ("Is the bar still Green?"); `setting-off` ("Turn off Controller → Let GDHub run the
controller, then press Done"; "Done", "I could not find it"), `setting-off-bar` ("What does the bar show now?": "Nothing, it is
off", "A moving rainbow", "Green, my colour", "Something else", "Not sure") and, from version 2, `own-colour-back` (a plain ask, no
ops: "Press Profile until the light shows your own colour, then press Done"; "Done", "It did not come back", "Not sure"; under the hold the app
does not read the profile slot, so there is nothing to count presses against). Version 1 ended with `profile-back` (the Full check's Profile step);
the reader still reads it.

Every attempt of a run of a template with `underHold` carries `hold` (`{atStart?, atEnd?}`; each `{state, lapses, lapsesTotal,
setUps}`): the engine's hold status as the app's mirror had it when the step began and when it ended (`state` is the hold's word,
`off`, `settingUp`, `held`, `paused` or `stopped`; `lapses` the lapses in the last minute; `lapsesTotal` and `setUps` the lapses and
the set-ups since the engine started, which do not age out during a ten-minute step). Absent from every other run, so their bytes do
not change. The reader prints, for row 21, each check's answer or verdict, then the hold's status at the start of the run, every
change before a step or during one, the status at the end and the set-ups and lapses over the run, and shows `hold:` under each
step in the generic dump.

**`echo-survey`** ("Paddles and SAX: what the controller adds (survey)", no `paths`, `recordReceiver: true`, no `requires`)
has `record` steps only, apart from a closing `rest` step (a rest step is judged against the pad's state, which is known
only after the pad has posted once): each of the six keys alone ten times (`alone-<id>`), D-pad up held with each paddle
once (`up-held-<id>`), a paddle held with D-pad up, D-pad left, the opposite-echo paddle and a cross-pair paddle pressed
twice (`outer-right-…`), A held with SAX left and SAX left held with A (`a-held-sax-left`, `sax-left-held-a`), pairs
together twice (`together-outer`, `together-inner`, `together-sax`), then three Profile blocks (`profile-block-N`: hold
paddle outer right, press Profile once) each followed by the six keys three times (`profile-N-<id>`). Read the run file with
`python3 scripts/tools/echo-survey.py <run.json>`.

**`remap-paddles`** ("Remap check: paddles and SAX (App, then Driver)", `paths: ["engine","driver"]`, `recordReceiver: true`,
picker row 11). The owner's picks, in Mapping: Paddle outer right → R3, Paddle outer left → L3, Paddle inner left →
Nothing, SAX left → View, SAX right → Menu; Paddle inner right stays on Controller's profile. Reset afterwards (`Mapping →
Reset all remaps`). Every step carries `requires.mapping` `{"paddle_outer_right":"r3","paddle_outer_left":"l3",
"paddle_inner_left":"nothing","sax_left":"view","sax_right":"menu","paddle_inner_right":"built_in"}` and a written-out
expectation. 14 steps: `rest`; `outer-right`, `outer-left`, `inner-left`, `sax-left`, `sax-right` (each key ten times,
30 s: R3, L3, nothing, View, Menu); `inner-right-profile` (`builtInEcho`); `outer-right-dpad-up`, `outer-right-dpad-left`
(hold Paddle outer right, press the D-pad twice: D-pad up / left, R3 `background`); `dpad-left-outer-right` (hold D-pad
left, press Paddle outer right twice: R3, D-pad left `background`); `a-held-sax-left` (View, A `background`);
`together-outer` (both outer paddles together twice: L3 and R3, nothing else); `dpad-right` and `a` (alone). The four
"hold" steps say "Press the held control first". With D-pad left held first the controller cancels the paddle's D-pad right
against it, so D-pad right never reaches the receiver: that step's hiding verdict is `not exercised` and it proves the
recovery (D-pad left never drops on the pad). With the paddle held first the controller sends no direction while D-pad left
is down; the pad must show D-pad left (the filter's RECOVERED case). The A-held step is `cannot judge` for SAX left by
design (its echo is the background item). On a driver build that cannot hide the controller's own button the Driver pass
stands down at the question described under "Developer mode under remaps".

**`remap-triggers`** ("Remap check: triggers and three sources (App, then Driver)", `paths: ["engine","driver"]`, picker
row 12). Picks: G1 → LT, LT → RT (RT still sends RT), X → A, G5 → A. Every step carries `requires.mapping`
`{"g1":"lt","lt":"rt","x":"a","g5":"a","a":"a","rt":"rt"}` (so a leftover remap of A or RT cannot change what "A twice" and
"RT twice" test). 9 steps: `rest`; `g1` (digital, `items {lt: true}`: one full LT pull per press, RT still); `lt` (trigger,
`items {rt: true}`: RT, LT still); `rt` (trigger, RT); `x`, `g5`, `a` (digital, A); `hold-x-then-g5` (held, `item` A,
`releases ["x"]`); `pull-lt-rt-let-go-lt` (held, `item` RT, `releases ["lt"]`).

**`remap-g1-as-y`** ("Remap check: G1 sent to Y (App, then Driver)", `paths: ["engine","driver"]`) and
**`remap-swap-a-b`** ("Remap check: A and B swapped (App, then Driver)", same `paths`) check remapping end to end. The
owner makes the picks by hand first (`Mapping → G1 → Y`; `Mapping → A → B` and `Mapping → B → A`) and resets afterwards
(`Mapping → Reset all remaps`; an A/B swap left on breaks games). **Every** step carries `requires.mapping` (`{"g1":"y"}`;
`{"a":"b","b":"a"}`), because `requires` is step-level only, and every expectation is written out in the template
(`expect.items`, `expect.item`), so the template never checks the mapper against itself. `remap-g1-as-y`: `rest`; `g1`
(digital, expects `Y`); `y` (digital, expects `Y`); `hold-g1-then-y` (held, controls `["g1","y"]`, 6 s, `expect.item`
`Y`, `expect.releases` `["g1"]`). `remap-swap-a-b`: `rest`; `a` (expects `B`); `b` (expects `A`).

**`gkeys-volume`** ("Volume keys under a remap: G2, G3, G4 (App, then Driver)", `paths: ["engine","driver"]`, picker
order after `remap-swap-a-b`) checks that a remapped or silenced G key leaves the Mac's volume alone and a G key left
at its built-in function still changes it. The owner makes the picks by hand first (`Mapping → G3 → RB`, G4 left at
Mute (built in), `Mapping → G2 → Nothing`), sets the Mac's output to about half volume and not muted, and resets
afterwards (`Mapping → Reset all remaps`). Every step carries `requires.mapping` `{"g3":"rb","g4":"built_in","g2":"nothing"}`
and an explicit expectation: `rest`; `g3-rb` (digital, pad `RB`, `times` 2, `expect.volume` `unchanged`); `g4-mute-on`
(pad nothing, `times` 1, `changes`); `g4-mute-off` (the same again, a separate step, `changes`); `g2-nothing` (pad
nothing, `times` 2, `unchanged`). Digital steps have a 1 s release tail. The runner never sets a mapping.

**`t8-latency`** ("Latency: controller to pad, per press (App, then Driver) — T8 gate", `paths: ["engine","driver"]`)
is the evidence for the receiver-takeover gate rows G4a (Driver digital p50 at most 0.5 ms) and G4b (Driver at least
0.2 ms lower than App on digital and on stick onset), `docs/plans/receiver-takeover-plan.md` 9.3. Both passes run back
to back in one session. Steps: `flick-left` (stick, `flicks` 10, `requireDirections` false, 12 s), `tap-a` and `tap-b`
(digital, `times` 10, 10 s), `pull-rt` (trigger, `times` 5, 10 s), `circle-left` (the standard stick circle, 5 s).
Each step must also pass as an ordinary check. Compare the two passes' reports with `dev-run-compare.py`.

## Run report format

```
{ schema, startedAt, endedAt?, t0Ns, complete, requestedPath, effectivePath?, pathEvents, header, steps, notes }
```

| Field | Meaning |
|---|---|
| `schema` | 1. |
| `startedAt`, `endedAt` | ISO-8601 with the local offset (`2026-11-09T14:03:22+01:00`). `endedAt` absent if the run never finished writing. |
| `t0Ns` | The run's time zero, ns on `CLOCK_UPTIME_RAW`. |
| `complete` | `false` when the run was stopped, the app quit or an error ended it. The table is partial then. |
| `requestedPath` | What the owner or template asked for: `engine`, `shadow`, `driver`, or `inApp`. |
| `effectivePath` | What the engine reported it was **armed** with (`inert` for Engine, `shadow`, `live`), never the request. Absent if it was never observed. |
| `pathEvents` | `[{tMs, armed, fallback?, latched?, liveUnavailable, mappingNote?, wrote?}]`: every change of the engine's tap status during the run, and an entry with `wrote` (the value) for each path write a held step's actions made. |
| `notes` | Free text lines (for example how the path was put back). |

### Header

`appBuild`, `engineBuild?`, `dextBuild?` (builds that produced the run), `guiMode`, `padIdentity` (the virtual pad that
was read), `readerMatched` (how many devices matched; anything but 1 auto-pauses), `vpadMaxRateHz`, `xlateCore` (which
translator ran), `mapping` (the control mapping in force), `mappingHash` (SHA-256 of that mapping as sorted-keys
JSON), `templateId`, `templateVersion`, `templateSha256` (SHA-256 of the template as compact sorted-keys JSON; formatting
does not matter, any step change does), `decodeTable` (report layouts and placements the raw bytes were read with, so a
report stays interpretable after the tables change), and, only when the app had a reading, `profileAtStart` (the
controller's onboard profile slot, 0, 1, 2 …, as the app last knew it before the run began) and `profileName` (that slot's
name from the lights description, `Green`). Both are absent in a report from before they existed. A run with controller ops adds
`controllerChanged` and `restore` (see "Controller ops, questions and the power step"); readers ignore keys they
do not know, and the schema stays 1. A run of any controller but the Envision Pro adds `device` (its `DeviceRegistry` id; absent for the
Envision, so its reports keep their bytes), and a listening run adds `usbDevice` and `otherUsbDevices` (see "Listening runs").

### Steps, attempts, metrics

`steps[]` = `{index, stepId, kind, controls, expected, attempts}`. `expected` is the resolved expectation
(`{buttons, hat?, guide, lt?, rt?}`; empty = nothing on the pad; `lt` / `rt` = the pad trigger the step pulls, written only
when true). `attempts` holds every try at the step (Back and re-runs add
one). **The last attempt that is not `superseded` carries the result**; if all are superseded, the last.

An attempt: `startedNs`, `readyNs`, `windowStartNs`, `windowEndNs`, `superseded`, `pathUnconfirmed` ("Run anyway" after
a path confirmation timed out), `verdict`, `metrics`, `entryState` (pad state the judge started from; absent = no report
seen yet), `entryRaw` (last report of each ID before the step, hex), `effectivePath` (`{atReady, atStart, atEnd}`), `raw`,
and, only for a step with `expect.volume`, `volume`, and, only for a step that records the receiver, `receiver` and
`receiverDropped` and `pressSource` (see "Recording the receiver") and `softwareEvents`, `consumer` and their dropped counts (see "Software events
and consumer reports"), and, only for a step with controller ops or an ask step, `controller`, `answer`, `answeredMs`, `timedOut`
(see "Controller ops, questions and the power step"), and `afterBackRestore` (true only for an attempt that ran after a Back that put
the controller back first; absent otherwise and in older reports), and, only where they apply, `hiding` (`{conclusive, line, presses}`) and
`echoItem` (see "Paddles, SAX keys and the hiding check"), and `profile` (`{atStart?, atEnd?}`: the profile slot as the app
knew it at the step's Go and at its end, from the readings it was fed; a key is absent when unknown, the whole object when
both are; never an extra read), and `hold` (`{atStart?, atEnd?}` of `{state, lapses, lapsesTotal, setUps}`: only for a run of a template with
`underHold`, the engine's hold status as the app's mirror had it at the step's start and end; see row 21). The **change note**: a step whose expectation does not involve Profile (its controls do not
include the profile button and it is not a `profileBack` step) and whose `atStart` and `atEnd` are both known and differ gets
`profile changed: green → blue during the step (paddles and SAX send the new profile's buttons)` at the end of its
`metrics.detail`; the verdict is not changed.

`volume`: `{expect, verdict, consumerReports, keyReports, volumeEvents, muteEvents, deviceEvents, startScalar?,
endScalar?, startMuted?, endMuted?, hasVolume, hasMute}`. `expect` is the step's word; `verdict` has the same shape as the
attempt's (`inconclusive` = cannot judge, with the reason); `consumerReports` is the number of 0x11 reports from Go to the
end of the release tail and `keyReports` how many of them were a key going down; the three `…Events` are the change events
by kind (volume, mute, output device) in that span; `startScalar` / `endScalar` (0...1) and `startMuted` / `endMuted` are the
output device's state at Go and at the end (absent when the device has no such control); `hasVolume` / `hasMute` say
whether it has them. A report whose steps have no `expect.volume` carries no `volume` key at all.

`verdict` is `{"verdict": "pass" | "fail" | "skipped" | "inconclusive" | "invalid" | "recorded", "reason": "..."}`
(`recorded`: a `record` step, nothing judged; the reason says how much was recorded, and the table shows the word "recorded"
in grey with `Expected` "—" and `Seen` "receiver frames kept: N"; `inconclusive` with a reason starting `cannot judge:` reads
"Cannot judge"); `pass` has no
reason. A verdict word from a newer build reads as `inconclusive` with the word in the reason.

`metrics`:

| Key | Meaning |
|---|---|
| `padReports` | Pad reports read during the window and release tail. |
| `padChanged` | How many of them changed the held state (exact, no tolerance). |
| `rawDropped` | Raw reports left out of `raw` by the cap. |
| `framesSeen` | Frames the GUI saw from the receiver ("frames seen by the GUI"). |
| `framesPerSecond`, `movingMs` | Frame rate over the window; time the control was moving. |
| `expectedChanges` | Pad changes the receiver frames should have produced, when a reference was available. |
| `lossRatio` | `padChanged / expectedChanges`, absent without a reference. 1 means everything arrived. |
| `onsetMs` | First pad change minus first reference change, ms. |
| `values` | Per-kind numbers (`ls.xMin`, `ls.onsets`, `lt.peak`, `rt.pulls`, `bit.rises`, `bit.falls`, `hat.visited`, ...) and, for every step but `rest` when the receiver frames were available, the per-event latency (below). |
| `detail` | Words from the judge. |

### Per-event latency (`lat.*`)

For every step except `rest`, from the receiver frames and the pad reports of the step's window and release tail (kernel
timestamps on both sides, as in `scuf-envision/tools/latency/padlat.swift`). Milliseconds.

| Value | Meaning |
|---|---|
| `lat.n` | Receiver edges the pad answered. |
| `lat.unmatched` | Receiver edges the pad never answered before the next edge of the same kind: the real "lost" ones. |
| `lat.p50Ms`, `lat.p95Ms`, `lat.p99Ms`, `lat.maxMs` | Over the answered edges; absent when `lat.n` is 0. Percentile = nearest rank on the sorted list, index `Int((n - 1) * p + 0.5)` (padlat's). |

*Receiver edges* come from the receiver frames after `PassthroughPadMapper` and the sink's dead band (what the pad is
supposed to show): **digital** each press and each release of each expected pad item (a button, a D-pad direction,
Guide); **trigger** each pull (value rises to 0.5 or more) and the release after it (value falls to 0.05 or less), a pull
being armed again only after a release; **stick** each *onset* (the stick leaves the 12 % dead zone after being inside
it; it counts as back inside only after 60 ms there, so a spring-back wobble is one edge; the step's first frame counts
as coming from rest). A held step watches its held item (trigger or buttons) the same way.

*Match*: an edge is answered by the first pad report at or after its timestamp that **changed** the pad into the edge's
state (item down / item up, trigger at or above 0.5 / at or below 0.05, stick outside the dead zone after being inside)
and arrived before the next receiver edge of the same kind (same item and direction). Its latency is the difference of
the two kernel timestamps. Pad reports are read past the end of the release tail for this, so an edge near the end finds
its report. `detail` ends with `latency p50 0.12 ms (n=20, p99 0.31, max 0.40)` (`, 2 unanswered` inside the brackets
when some were).

### Raw reports and the cap

`raw[]` = `{tMs, id, bytes, phase}`; `bytes` is space-separated hex with the report ID first (`01 00 80 ...`),
`phase` is `ready`, `window` or `release`. The judge sees the full stream, but a file keeps the **first 4000 and the last
2000** reports of each attempt; `metrics.rawDropped` counts the ones cut from the middle.

### Listening runs

A run of a listening template has `requestedPath` and `effectivePath` both `"none"` and `pathEvents` empty: nothing was switched, and nothing
was decoded (`padIdentity` and `readerMatched` are empty). What was read is in the header and in the attempts.

**Header.** `device` is the controller's registry id. `usbDevice` is the USB identity the run read, and `otherUsbDevices` the other
identities it saw when the receiver came back as another product, in the order seen (absent when there was none). Each is
`{ vendorId, productId?, product?, bcdDevice?, interfaces }`; `productId` and the rest are absent when no interface of the listed products
appeared (the block then has only the template's vendor). No identifier of the unit is in it, never a serial. `interfaces` has one entry per distinct HID
interface (a replugged one is not listed twice):

| Key | Meaning |
|---|---|
| `usagePage`, `usage` | The interface's primary usage, hex strings. |
| `usagePairs` | Every `page:usage` pair it declares (`"0x0001:0x0005"`). |
| `descriptorSha256` | SHA-256 of the report descriptor bytes. |
| `descriptor` | The report descriptor itself, lowercase hex without spaces, so a reader can name fields without guessing. Left out when the interface gave none. A descriptor belongs to the product, not to the unit. |
| `maxInputReportSize`, `maxOutputReportSize`, `maxFeatureReportSize` | The sizes the registry reports, in bytes. |
| `otherPrograms` | Names (no pid) of other programs that held the interface open, this app left out. |
| `usbInterface` | Only for an interface read through `match.usbInterfaces`: `{ number, interfaceClass, subClass, interfaceProtocol, endpointAddress, maxPacketSize }`, the USB interface number, its class triple (decimal), and the interrupt IN endpoint read with its packet size. Such an interface has no usage, no descriptor and no `otherPrograms` (`usagePage` and `usage` are `0x0000`, `maxInputReportSize` is the packet size). Left out for a HID interface. |

**Sound devices (`audioDevices`).** The header of a run of a template with `watchAudio` also has `audioDevices`, one entry for each sound device
the watch began on, in the order met (absent when none was found or the template has no `watchAudio`). An entry has no identifier of the
unit; `index` is only the order the run met it.

| Key | Meaning |
|---|---|
| `index`, `name` | The order met (from 0) and the device's name as the Mac shows it. |
| `roles` | Why it is watched: `matched` (its name has the USB product's name), `default output`, `default input`. |
| `inputChannels`, `outputChannels` | Channels the device has for each scope. |
| `atStart` | `[{scope, property, channel, value}]`: what each watched property said when the watch began on this device (same words as `audioEvents`). |
| `addedMs` | Milliseconds from the run's start to that moment: about 0 for the devices found at the start, later for one that became the default or appeared during the run. |

**Attempts.** Every step of a listening run (asks too) records, under these keys; they are absent from every other run:

| Key | Meaning |
|---|---|
| `deviceReports` | `[{n, t, src, id, hex}]`: reports kept whole. `n` counts every report of the run, `t` is milliseconds from the step's window start (negative before it), `src` is the run's own number for the interface (a replugged interface gets a new one), `id` the report id (0 when the descriptor has none), `hex` the report as delivered (the id byte first when the descriptor has ids). A report in which a press-class bit changed is always kept; one where only motion or noise bits changed is kept every Nth report (about 25 a second), so 250 reports a second do not fill the cap. |
| `deviceReportsDropped` | How many did not fit under the 4000 reports of a step (motion stops at three quarters of that, so presses always have room). Absent when none. |
| `deviceSummary` | `[{src, id, reports, bytes, firstReports, lastReports}]`, one per stream (an interface and a report id). `bytes` is `[{byte, changes, min, max, first, last}]` for every data byte of the report; `firstReports` and `lastReports` are the first and last 50 reports whole (hex), so the format of motion and timestamp bytes can be read and a battery byte is not missed. |
| `usbEvents` | `[{t, event, vendorId, productId, product?, bcdDevice?, interfaces, listed}]`: arrivals and departures of USB devices of the template's vendor. `event` is `arrived`, `left` or `present` (already plugged in when the watch began); `interfaces` is `[{number, interfaceClass, subClass, interfaceProtocol}]` from the registry; `listed` says the product is one of the template's `match`. Registry reads only. |
| `interfaceEvents` | `[{t, event, src, productId, usagePage, usage, interfaceNumber?}]`: HID interfaces of the listed products attaching (`attached`) and going away (`detached`); a USB interface read through `match.usbInterfaces` has `interfaceNumber` (its USB interface number) and `0x0000` for the usage. |
| `learnedNoise` | Only on a `learnNoise` step: `[{src, id, mask}]`, the run's noise mask for each stream as it stood when the step ended, as hex (a bit set = that bit moved by itself). |
| `audioEvents` | Only in a run of a template with `watchAudio`, and only when something changed in the step: `[{t, device, scope, property, channel, value, from?}]`. `t` is milliseconds from the step's window start, like `deviceReports`. `device` is the sound device's name. `scope` is `output` or `input`. `property` is `volume` (a scalar 0 to 1), `mute` (0 or 1), `dataSource` (the device's number for its current source) or `default` (the system's default device for that `scope` is now `device`; `value` is 1). `channel` is 0 for the main element, otherwise the channel (1 and up). `value` is the new value and `from` the one before it (absent when it was not known). |
| `audioEventsDropped` | How many changes did not fit under the 400 a step keeps. Absent when none. |
| `usbHolders` | Only in a run of a template with `watchUSBHolders`, and only when a watched interface was there: `[{t, at, product, interfaceNumber, interface, holders}]`, two records for each watched interface, one with `at: "start"` and one with `at: "end"`. `t` is milliseconds from the step's window start (negative before it; for a question from when it opened). `product` is the USB product id of the device (`"0x3a2a"`), `interfaceNumber` the interface's number (5 for the Xbox-protocol interface of a receiver), `interface` its `class/subclass/protocol` in decimal (`"255/93/1"`), `holders` the process names (no pid) of the programs that had it open, empty when nobody did. |

What the USB-interface listener says that is not an interface event goes into the report's `notes` (found under "Header"), each ending with the time
into the run: an interface held by a driver or program and left alone, an open that failed (with the system's error text and code), an interface
with no interrupt IN endpoint, a read that stopped.

An `ask` adds `answer`, `answeredMs`, `typed` (the owner's own words) and `timedOut` as it does in any run.

**Worked example** (from `Tests/GDHubTests/Fixtures/dev-runs/listening-sample.json`, trimmed). The header names the device and carries the descriptor:

```json
"header": { "device": "omega", "templateId": "listen-sample",
  "usbDevice": { "vendorId": "0x1b1c", "productId": "0x3a29", "product": "TEST RECEIVER", "bcdDevice": "0x0402",
    "interfaces": [ { "usagePage": "0x0001", "usage": "0x0005", "usagePairs": ["0x0001:0x0005"],
      "descriptor": "05010905a101850109300931...", "descriptorSha256": "abab...",
      "maxInputReportSize": 64, "maxOutputReportSize": 64, "maxFeatureReportSize": 63, "otherPrograms": ["Some Program"] } ] },
  "otherUsbDevices": [ { "vendorId": "0x1b1c", "productId": "0x3a2a", "product": "TEST RECEIVER (BOOT)", "bcdDevice": "0x0101", "interfaces": [ "..." ] } ] }
```

Step `still` (hands off) ends with the bytes that moved by themselves, and step `press-cross` ("Press ✕ once") keeps the press whole. Byte 8 goes
from `08` (hat idle) to `28` (bit 5, `Button 2` in the descriptor) and back:

```json
"learnedNoise": [ { "src": 0, "id": 1, "mask": "00 00 ... fe ff f8 ff ... 03 00 ..." } ]
"deviceReports": [ { "n": 1550, "t": 1200, "src": 0, "id": 1, "hex": "01 80 80 80 80 00 00 00 28 00 ..." } ]
"deviceSummary": [ { "src": 0, "id": 1, "reports": 1000,
  "bytes": [ { "byte": 8, "changes": 2, "min": 8, "max": 40, "first": 8, "last": 8 }, "..." ] } ]
```

The last step has the receiver leave and come back as another product:

```json
"usbEvents": [ { "t": 600, "event": "arrived", "vendorId": "0x1b1c", "productId": "0x3a2a", "product": "TEST RECEIVER (BOOT)",
                 "bcdDevice": "0x0101", "interfaces": [ { "number": 0, "interfaceClass": 3, "subClass": 0, "interfaceProtocol": 0 } ], "listed": true } ],
"interfaceEvents": [ { "t": 600, "event": "attached", "src": 1, "productId": "0x3a2a", "usagePage": "0xff42", "usage": "0x0001" } ]
```

A run of a template with `watchAudio` (the fixture's has it) lists the sound devices in the header, and the step in which a sound changed
carries the change, here a made-up volume that went up during the press step:

```json
"header": { "audioDevices": [ { "index": 0, "name": "TEST RECEIVER", "roles": ["matched", "default output"],
  "inputChannels": 1, "outputChannels": 2, "addedMs": 0,
  "atStart": [ { "scope": "output", "property": "volume", "channel": 0, "value": 0.4 },
               { "scope": "output", "property": "mute", "channel": 0, "value": 0 } ] } ] }
"audioEvents": [ { "t": 1100, "device": "TEST RECEIVER", "scope": "output", "property": "volume", "channel": 0, "value": 0.46, "from": 0.4 } ]
```

`scripts/tools/raw-survey.py` prints the devices under the header ("Sound devices watched (read only)") and each change under its step
("sound: TEST RECEIVER output volume 0.40 → 0.46 at 1.100 s").

The fixture is written by the real encoder from synthetic data (the Omega's descriptors from `scuf-omega/captures`, a scripted clock), and a test fails
when it drifts from the encoder (`GDHUB_WRITE_DEV_FIXTURES=1 swift test --filter DevListeningFixtureTests` rewrites it). A Python test fails when a key of
that fixture's header or attempts is not named in this file.

### Time bases

- All `*Ns` fields (`t0Ns`, `startedNs`, `readyNs`, `windowStartNs`, `windowEndNs`) are nanoseconds on `CLOCK_UPTIME_RAW`,
  the same base as the HID kernel timestamps.
- `raw[].tMs` is milliseconds relative to that attempt's **window start**. **Negative = the ready phase**, before Go.
- `pathEvents[].tMs` is milliseconds from the run start (`t0Ns`).

### Trimmed example

```json
{
  "schema": 1,
  "startedAt": "2026-11-09T14:10:05+01:00",
  "endedAt": "2026-11-09T14:10:40+01:00",
  "t0Ns": 1000000000,
  "complete": true,
  "requestedPath": "driver",
  "effectivePath": "live",
  "pathEvents": [{ "tMs": 0, "armed": "live", "liveUnavailable": false }],
  "header": {
    "appBuild": "41", "engineBuild": "41", "dextBuild": "7",
    "guiMode": "engine", "padIdentity": "xbox-bt16-02e0", "readerMatched": 1,
    "vpadMaxRateHz": 1000, "xlateCore": "c",
    "mappingHash": "5c5c...", "templateId": "sample", "templateVersion": 2, "templateSha256": "abab..."
  },
  "steps": [
    {
      "index": 1, "stepId": "rt", "kind": "trigger", "controls": ["rt"], "expected": { "buttons": [], "guide": false },
      "attempts": [
        {
          "superseded": false,
          "startedNs": 1000000000, "readyNs": 3000000000, "windowStartNs": 3500000000, "windowEndNs": 6500000000,
          "verdict": { "verdict": "fail", "reason": "trigger peak 0.62 (needs 0.90)" },
          "metrics": { "padReports": 250, "padChanged": 30, "expectedChanges": 40, "lossRatio": 0.75, "onsetMs": 4,
                       "framesSeen": 175, "framesPerSecond": 58.3, "movingMs": 1200, "rawDropped": 0,
                       "values": { "lt.peak": 0.62 }, "detail": "" },
          "effectivePath": { "atReady": "live", "atStart": "live", "atEnd": "live" },
          "raw": [
            { "tMs": -20.0, "id": 1, "bytes": "01 00 80", "phase": "ready" },
            { "tMs": 310.5, "id": 1, "bytes": "01 01 80", "phase": "window" }
          ]
        }
      ]
    }
  ],
  "notes": []
}
```

(The real files are pretty-printed with sorted keys and carry the full `mapping` and `decodeTable`; samples produced
by the Swift encoder are in `Tests/GDHubTests/Fixtures/dev-runs/`.)

## Comparing two reports

```
scripts/tools/dev-run-compare.py A.json [B.json]
        [--loss-threshold 0.10] [--onset-threshold 5] [--latency-threshold 0.1] [--json]
```

Python 3, standard library only. Typical use is the same template run on two paths: the Engine report as A, the
Driver LIVE report as B.

**One report** prints a header block (startedAt, requested/effective path, template id, version and short sha256,
short mappingHash, complete or not, app/engine/dext builds, pad identity, notes) and a table with one line per step:
`#`, `stepId`, `kind`, `controls`, `verdict`, `detail` (the verdict reason, else the judge's words), `padReports`,
`padChanged`, `lossRatio`, `onsetMs`, `framesSeen`, `effectivePath`, and, when any step carries latency, `lat.n`,
`lat.p50Ms`, `lat.p99Ms`, `lat.unmatched` before `effectivePath`, and, when any step carries a `volume` object, a
`volume` column (`unchanged: pass (keys 2, vol 0, mute 0, 50% unmuted -> 50% unmuted)`; an `inconclusive` volume verdict
reads `cannot judge`). The numbers come from the step's final attempt.
`—` means "not recorded".

**Two reports** print both of those, then:

1. `WARNING:` lines when the runs are not like for like: `templateSha256`, `mappingHash`, `effectivePath`,
   `padIdentity`, `xlateCore`, `vpadMaxRateHz` differ, and when a run is incomplete. A different `effectivePath` is
   expected when comparing paths; the others mean the numbers are not directly comparable.
2. A side-by-side table **paired by `stepId`** (not by position): `verdict A/B`, `lossRatio A | B | Δ`,
   `onsetMs A | B | Δ`, `padChanged A/B`, and, when either run has latency, `lat.p50Ms A | B | Δ` and
   `lat.p99Ms A | B | Δ`, and, when either run has a `volume` object, `volume A/B` (`pass`, `fail`, `cannot judge`). A step present in only one run shows `—` on the other side and is not a
   difference by itself (it is how an incomplete or shorter run looks). The `diff` column carries `*` and the reasons:
   `verdict` (the verdict word changed), `volume` (both runs have a volume check and its verdict differs), `lossRatio` (|Δ| above `--loss-threshold`, default 0.10), `onsetMs` (|Δ| above
   `--onset-threshold`, default 5 ms), `lat.p50Ms` (|Δ p50| above `--latency-threshold`, default 0.1 ms; p99 is shown, not
   marked). Δ is B minus A.
3. When both reports carry latency, a last line, for the gate rows G4a and G4b:
   `Latency gate: digital p50 A 0.400 ms / B 0.150 ms (Δ -0.250 ms), stick onset p50 A 0.500 ms / B 0.200 ms (Δ -0.300 ms)`.
   Each figure is the n-weighted median (by `lat.n`; a tie between two values is their mean) of the `lat.p50Ms` of the
   steps of that `kind` (`digital`, `stick`) present in both reports. `—` when a kind has no such step. Same line under
   `gate` in `--json`.

Exit codes: **0** nothing marked; **1** a paired verdict differs or a marked difference exists; **2** a file is
unreadable, is not a report, or has a schema newer than 1. `--json` prints the same comparison (pairs, marks, header
warnings, thresholds, `latencyThresholdMs`, `gate`, both row sets) as JSON. Note that a Driver run that is faster than the
App by more than 0.1 ms is a *marked* difference, so comparing App with Driver on `t8-latency` exits 1 by design.

Tests: `python3 -m unittest discover -s scripts/tools`. The fixtures are generated by the Swift encoder
(`GDHUB_WRITE_DEV_FIXTURES=1 swift test --filter DevRunReportFixtureTests`), so the tool and the app share one schema.

## Reading a listening run

```
python3 -I scripts/tools/raw-survey.py RUN.json [--step N] [--json]
```

Python 3, standard library only (it loads `scripts/tools/hid_descriptor.py`, a small descriptor parser that classifies bits as the app does). It reads
the run file of a listening template and prints the header's device block (product, ids, bcdDevice, each interface's usage pairs, descriptor SHA-256,
the programs that held it open; for an interface read through its interrupt IN endpoint, its number, class triple and endpoint), the run's notes about USB interfaces, then per step: its number (from 1), id, kind and verdict; for a listen step which byte and bit went on and off and
when, named from the descriptor in the header (`byte 8 bit 5 Button 2 on at 1.204 s, off at 1.391 s`, `Hat 0 (N)`, `vendor 0xff00:0x21 bit 3`);
per stream the report rate and the longest gap between kept reports; each byte that changed with its range and number of changes (and whether it
moved while the controller was held still); reports of other interfaces; interface and USB arrivals and departures; and an ask's answer. The run file keeps a step's
`stepId` but not its title, so the tool prints the id. Bits of an Xbox-protocol interface are named from the packet layout above (`byte 3 bit 4 A on at 1.204 s`;
`byte 17 bit 5 extra byte 17 bit 5 on at …` for a vendor's extra key), and the bytes of its streams are named too (`byte 4 (LT): 0–200`). `--step N` prints one step, `--json` the same data as JSON. A file that is not a listening run (no
`usbDevice` in the header and no `listen` step) is refused with exit 2 and one line; an Envision run is read by `scripts/tools/controller-tests.py`.
