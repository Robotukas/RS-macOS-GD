# Profile colour and light zones

Status: plan v2 (2026-11-28): an independent read-only review against the code raised 10 findings (1 blocker, 4 major, 5 minor), all confirmed and folded in under "Review fixes (v2)" at the end; where a section above disagrees with them, the fixes win. Mockup: `docs/mockups/profile-colour-v3.html`, **approved by the owner ("OK All",
2026-11-28)** with choices A–D as recommended:
A — lights are zones placed from the list, plus a status-strip item and a Controller-menu line; B — row 1's Profile step
checks the colour itself; C — light names show for the selected light in Edit layout and on hover elsewhere; D — battery
colours start from guessed levels and are corrected later. Earlier versions: v1 (`profile-colour.html`, glowing Profile
button), v2 (`profile-colour-v2.html`, first light zones).

Owner's words that shape it: "Can you actually identify colour from controller? So it would reflect on App"; "I do think
this one have zones in that colour indicator, do buttons as well have colours or some of them?"; "Yes, light zones";
"Part of it" (where the colour shows) and two phone photos; "I think G3 mainly for profile lighting"; on G4 (mute): "it
doesn't change, but … we can add more features which is lack"; "OK All".

Facts it rests on:
- The active onboard profile slot is Bragi property **0x6E** on the controller (target 0x09): 0 blue, 1 red, 2 green; each
  Profile press steps it +1 mod 3 (`docs/protocol/envision-pro-receiver.md`, "Active onboard profile"). SCUF's manual
  fixes the colours per slot (slot 1 blue, 2 red, 3 green); custom lighting only shows while iCUE runs.
- The owner's photos (blue, then green profile, 2026-11-28; not stored in the repository): the profile colour lights the bar
  under the G keys (end of G1 to start of G5) and the G2, G3 and G4 labels; G1 and G5 stay dark; a small lightning bolt
  under the bar, left of G3, is amber at 42 % battery (the manual's "medium"). Pressing G4 changes no light.
- The app already reads battery (0x0F) every minute and the Mac's output mute (CoreAudio, Developer row 7). It sees every
  Profile press (button 17 in the receiver's gamepad report) on every path, because the GUI keeps its own non-exclusive
  read of the receiver.

Rule: generic for any device. The lights a device has, what each shows and the colours come from a bundled description
file, not from code; nothing SCUF-specific is built into the feature.

## Phases

| Phase | Title | Driver replacement? | Exit | Status |
|---|---|---|---|---|
| L0 | Plan, independent review folded in | No | Review findings folded in | ✅ done 2026-11-28 (10 findings: 1 blocker, 4 major, 5 minor; all folded in) |
| L1 | Model: the lights description, light placements in the layout, merge on load, zone machinery over buttons and lights | No | Tests green; the owner's four layout fixtures decode and re-encode byte for byte, and also load, merge and write back unchanged (fix 2); a layout with lights round-trips; button consumers see no light (counts and Full check unchanged); the zone-site grep is clean (fix 4) | ✅ done 2026-11-28 (1336 tests; the owner's four layouts load, merge and write back unchanged on every loader; Edit layout + Cancel / Done without an edit leave the file alone; the zone-site grep is clean, three sites marked buttons-only; not installed: no visible change yet) |
| L2 | Reading: profile slot (0x6E) on connect, after each Profile press and every minute; the Mac's mute as a live value | No | Tests green with a fake channel: read order, the press-triggered read, clearing when inactive | ✅ done 2026-11-28 (1373 tests; slot read on activation, every 60 s with the battery, 0.25 s after a Profile release with one follow-up at 1 s when unchanged; after a timeout replies are drained 0.3 s before the next request; battery outside 0–1000 ‰ and slots outside the description are no reading; HostAudioState with its own observer; not installed) |
| L3 | Live view: lights drawn in their colours, the strip item, the Controller-menu line | No | Installed app-only; seen on screen: the strip and menu follow a Profile press; layout and mapping equal to their copies | ✅ done 2026-11-28 (`bf3e894`, 1402 tests, installed app-only on driver 24; layout and mapping equal to `pre-install-1128-1458`; seen: strip "● Green profile" beside the battery, Controller menu "Profile: Green", the 60 s reads in the log; the owner pressed Profile three times: "Pressed, it followed"; the delay from a press to the new value was not measured (no recording ran during the presses); lights on the drawing come with L4) |
| L4 | Editor: "Lights to place" in Edit layout → Zones, every zone tool on lights, no overlap warnings for lights | No | Installed app-only; seen on screen: a light dragged on, moved, reshaped, followed, sent back; Cancel restores the layout byte for byte | ✅ done 2026-11-28 (1416 tests; installed app-only on driver 24 at 15:51, layout and mapping equal to `pre-install-1128-1550`; seen on screen: "Lights to place (6)" with six amber chips in Edit layout → Zones, Profile light (G3) dragged onto G3 (list down to 5, bar "Selected: Profile light (G3) (a light)" with the shape tools, Back to the list, Undo and the Follow box, its name above it), a press at the centre of the thin light moved it (the thin-zone fix), Cancel restored the layout byte for byte (the editor's autosave left its usual two backups). Not seen on screen: hover names, follow and shapes on a light (unit-tested), lights glowing in the live view (the owner places them in L6)) |
| L5 | Developer mode: the profile in every report, the change note, row 1's Profile step checks the colour | No | Tests green; docs updated; installed; row 1's last step seen passing on the owner's controller | ✅ 2026-11-28 18:18 (built and tested: 1437 Swift + 132 Python tests; installed 18:00, build 24; row 1 on Driver 32/32 pass, header Green; the Profile step ended after 4.8 s of its 10 when the light was Green again; see "L5 result") |
| L6 | Owner places the lights; results, docs, HANDOFF | No | Owner's OK | ⏸ on hold 2026-11-29: all six lights placed (copy in the owner's rollback folder, `lights-placed-1128-1827`); the owner asked for lights that share a button's zone, a Mute light that follows the key that mutes, and real control of the controller's lights and keys; see `docs/research/controller-hardware-vs-app.md` |

App-only installs throughout (`scripts/build-xcode.sh --no-open --release --same-build`); driver build 24 untouched. Before
every install: copy `envision-pro-layout.json` and `envision-pro-mapping.json` to `~/GDHub-rollback/`, compare after the
relaunch. Tests never touch the real data folder (`MappingStore.testSupportDirectory`).

## Model (L1)

### The lights description (bundled, read only)

A new bundled file `Resources/envision-pro-lights.json` describes the device's lights. It is not copied into the owner's
data folder and is never written:

```
{
  "profile": { "button": "profile",
               "slots": [ {"name": "Blue",  "color": "#3d8bff"},
                          {"name": "Red",   "color": "#ff4f4f"},
                          {"name": "Green", "color": "#34c759"} ] },
  "battery": { "levels": [ {"atLeast": 60, "name": "high",     "color": "#34c759"},
                           {"atLeast": 25, "name": "medium",   "color": "#ffb020"},
                           {"atLeast": 10, "name": "low",      "color": "#ff4f4f"},
                           {"atLeast": 0,  "name": "critical", "color": "#ff4f4f", "blink": "fast"} ] },
  "lights": [
    {"id": "light.profile", "name": "Profile light (G3)", "source": "profile", "view": "front"},
    {"id": "light.bar",     "name": "Light bar",          "source": "profile", "view": "front"},
    {"id": "light.g2",      "name": "G2 light",           "source": "profile", "view": "front"},
    {"id": "light.g4",      "name": "G4 light",           "source": "profile", "view": "front"},
    {"id": "light.battery", "name": "Battery light",      "source": "battery", "view": "front"},
    {"id": "light.mute",    "name": "Mute light",         "source": "hostMute", "view": "front", "color": "#f4f4f8"}
  ]
}
```

- `source` is one of `profile` (the slot's colour), `battery` (the level's colour), `hostMute` (lit while the Mac's output
  is muted; the controller has no such light, the owner asked for it). An unknown source: the light is listed and placed
  normally but never lit.
- The battery levels are the owner-approved guess (choice D); correcting them is an edit of this file.
- Light ids start with `light.`; a test holds them unique against every control id.

### Light placements (in the owner's layout file)

`ControlLayout` gains `lights: [Control]?`, encoded under a new top-level key `lights`. Each entry is a `Control` with
`kind = .light` (a new `Kind` case), `label` = the light's name, `view`, `x`, `y`, `order` (1000 + index), and the zone
fields the zone machinery already uses: `zone`, `placed`, `follow`. The label fields (labelX, leader…) stay nil: lights
have no callouts.

- **Never in `controls`.** The encoder writes lights only under `lights`; `controls` keeps button, stick and trigger. An
  older build decodes `Kind` strictly and would reject the whole layout on a `"light"` inside `controls`; a top-level key
  it does not know it simply drops. So a rollback to an older app keeps the owner's layout and only loses the light
  placements on its next save.
- **Decoding** is lenient per element: a light entry that does not decode is dropped, the layout is kept. A `controls`
  entry with `kind: "light"` (never written by any build) is moved to `lights`.
- **Encoding**: `lights` is written only when non-nil; a file without the key re-encodes byte for byte (the owner's four
  fixtures in `Tests/GDHubTests/Fixtures/layouts/` are the proof).
- **Merge on load** (new; today there is no merge): after the layout loads, every described light missing from `lights`
  is added unplaced (`placed: false`, view from the description); placements whose id is not described are kept but not
  drawn or listed. The merge is in memory only: loading never writes the file. The file gains `lights` on the next save
  the owner makes (an edit), which is when the layout is backed up anyway.

### One set of zone machinery for buttons and lights

The zone code identifies zones by control id and loops over `layout.controls`. Rather than putting lights into `controls`
(where every button consumer would have to learn to skip them: Learn, Mapping, Developer, hit testing, callouts,
overlap), lights stay in their own array and the zone code works on both:

- `ControlLayout.zoneItems: [Control]` = `controls + (lights ?? [])`; `zoneItem(id:)`; a mutating
  `updateZoneItem(id) { }` that writes to the right array.
- Switched to zone items: `EnvisionProDevice.updateControl` / `editLayout` (renamed or overloaded so a light id works),
  `applyingFollows`, `ZoneFollowModel` (candidates, propagation), `ZoneAlign`, `ZoneSelection` (prune, marquee
  `zonesTouching`), `ZoneListModel` (unplaced, dropped), `ZoneGeometry.cache`, the edit layer's draw order.
- Not switched (they keep seeing buttons only): Learn, Mapping and remap menus, `RemapLighting`, Developer templates and
  `allControlIDs`, `ZoneDrawing.drawOrder` for hotspots and callouts, `ZoneOverlap.tooClose`, `MapBlobEncoder`, the loupe.
- Follow: a light may follow a light or a button zone (the G2 and G4 lights following the Profile light; a G-key light
  could follow its G key's shape). A button never follows a light (lights are not offered as leaders to buttons).
- `Kind.light` is handled in every exhaustive switch (`DevBuiltins.step(for:)`, `DevKind.fits`, `LearnSession`,
  `DevPadOverlay`) as "not a pressable control"; none of them can receive a light, and a test proves the lists they get
  hold no light.

### Tests (L1 exit)

- The four owner fixtures decode and re-encode byte for byte; none gains `lights` from decoding alone.
- A layout with lights (placed, unplaced, a polygon, a follow link to a light and to a button) round-trips; the encoded
  `controls` never contains `"light"`.
- An older-build check: the encoded file decoded with a copy of the old `Kind` (button, stick, trigger) and the old keys
  succeeds and yields the same controls.
- Merge: a layout without lights gains every described light unplaced; one with some placed keeps them; an unknown light
  id is kept, not drawn, not listed; loading writes nothing (file mtime and bytes unchanged).
- Bad input: a light entry with a NaN zone, an unknown source, a duplicate id, an id equal to a control id: the layout
  is kept, the bad light is dropped or unlit, as specified.
- Button consumers: `controls.count` stays 31 for the bundled layout; Full check still has 32 steps; Learn's list,
  Mapping's unplaced strip, `ZoneOverlap.tooClose` and the hotspots' draw order hold no light.
- Zone machinery on lights: drop, move, resize, shape change, polygon points, turn, follow (light → light, light →
  button), align (a light and a button together), back to the list, undo; follow propagation from a button to a light
  follower.

## Reading (L2)

- `BragiProperty.profileSlot = 0x6E`. `EnvisionProControl` publishes `profileSlot: Int?`:
  read in `readAll()` (on becoming active), on the existing 60 s timer with the battery, and once ~0.25 s after the
  release of the description's `profile.button` (debounced: several presses within the window give one read). Cleared to
  nil when the controller is not active, like the battery. A value outside the description's slots counts as unknown.
- The press hook: `EnvisionProDevice.ingest` already diffs frames; on the profile button's release it calls a closure
  wired in `App.swift` to `control.refreshProfileSoon()`. The read goes through the existing serial queue, so it never
  collides with a battery or sleep request.
- The Mac's output mute: `CoreAudioVolumeObserver` (Developer) is reused through a small app-level `HostAudioState`
  (`@Published outputMuted: Bool?`) that starts with the app and follows the default output device; nil when the output
  has no mute.
- Tests: a fake `send` that answers GETs; read order on activation; the press-triggered read and its debounce; clearing
  when inactive; an out-of-range slot; `HostAudioState` with a fake observer.

## Live view (L3)

- **Lights** are drawn on their picture from their zone (the same `ZoneShape`), under the hotspots and labels, as a
  coloured glow (fill plus a soft blur) in the colour their source gives. A light with no colour right now (controller off,
  slot unknown, Mac not muted) is not drawn. The critical battery level blinks (0.5 s); nothing else animates. Lights take
  no clicks in the live view (a hotspot on top keeps its clicks); hovering shows "Profile light (G3): green".
  Accessibility: each lit light is an element "Profile light (G3), green".
- **Status strip**: after the battery, a dot in the slot's colour and "Green profile"; tooltip "The controller's onboard
  profile: the colour of its Profile light. Press Profile on the controller to step through blue, red and green." Hidden
  when the slot is unknown (owner's rule: hidden, not greyed).
- **Controller menu**: "Profile: Green" under "Battery: N%"; hidden when unknown.
- Developer mode and Learn keep today's screen (lights are drawn there too, they are part of the picture's state).

## Editor (L4)

- The list strip in Edit layout → Zones shows a second group after the zones: "Lights to place (N) — drag one onto the
  picture where the light is:", chips styled as lights (dashed amber, a small dot). Mapping's strip never lists lights.
- Every zone tool works on a selected light: move, resize, shape (circle, pill, rectangle, polygon with points), turn,
  Redraw outline, Reset zone, Follows / mirror / position, Align with other zones, Back to the list, Undo, Cancel.
- Lights are drawn in the edit layer with a dashed amber outline filled with their current colour at half strength; the
  selected light shows its name above it (choice C); others show their name on hover.
- `ZoneOverlap.tooClose` ignores lights entirely (a light sits under or beside a button by nature).
- A dropped light starts as a pill 0.06 × 0.012 of the picture width (lights are thin); the description may give a
  default size per light later.
- Carried from L1: on a pill that thin the thickness handles sit about 4 px from its centre, inside the 9 pt handle-hit
  radius, so a press at the centre of a selected thin light grabs a handle instead of moving it. L4 gives the body priority
  over handles closer than the hit radius (or keeps a minimum handle spacing), with a test.

## Developer mode (L5)

- `DevRunHeader` gains `profileAtStart: Int?` and `profileName: String?`; `DevAttempt` gains `profile:
  {atStart: Int?, atEnd: Int?}` (read at the step's Go and at its end; nil when not read). Decoding stays tolerant
  (`decodeIfPresent`); `schemaVersion` stays 1 (new optional fields only).
- A step whose expectation does not involve Profile and whose `atStart != atEnd` gets a note in its detail: "profile
  changed: green → blue during the step (paddles and SAX send the new profile's buttons)". The verdict is unchanged.
- Row 1's Profile step: title "Press Profile until the light is <start colour> again", detail "Press Profile; the light
  steps blue, red, green. Stop when it is <start colour> again (three presses).", `expect.profileBack = true` (new
  `DevExpect` field). The step ends when, after at least one Profile press, a read returns the run's `profileAtStart`; it
  passes when the pad stayed quiet and the slot is back; "Time's up" behaves as for every step (wait, Try again, Skip).
  When the start slot is unknown (read failed), the step falls back to today's "press twice, pad quiet" and says so.
- The bundled `dev-script-full.json` is regenerated (template version bumped); `DevTemplateTests` drift check updated.
- `docs/protocol/developer-mode-files.md`: header and attempt fields, `profileBack`.
- `scripts/tools` readers: check `dev-run-compare.py` and friends ignore the new keys (their tests stay green).

### L5 result (2026-11-28 18:18)

Row 1 ("1. Full check"), Driver, run `2026-11-28T18-15-27_driver_full.json`: 32 of 32 steps pass (one attempt of LT
superseded by a retry, as usual). Header `profileAtStart: 2`, `profileName: Green`; every attempt carries `profile`
(Green at start and end throughout, so no change notes). The Profile step closed on the colour, not on a count: window
4.77 s of 10, detail "The light is green again after 4 presses." From Green the light needs three presses; the
controller and the app's strip both read Green afterwards, so the step did not end on a stale reading. The owner
pressed four times (18:20), so the count is right and one press did not step the colour (which one is not known; the
step's text never promises a number of presses). No change to the counting.

## Owner (L6)

The owner drags the lights onto the picture where their photos show them (Profile light on G3's label, the bar, G2 and
G4, the battery bolt; the Mute light wherever they like, e.g. on G4), presses Profile and watches the colours follow,
runs row 1 once. Optional: plug in the USB cable and read property 0x10 (battery status) to learn whether "charging" can
be shown (not in this plan's scope until known). Results, docs, HANDOFF.

## Not in this plan

Changing the profile or any light from the app (writes to the controller, untested); charging state (0x10 unknown);
naming profiles; G1 (mic mute) and G5 (eco) as lights (their labels stay dark on the controller; whether G1 changes any
light is not checked yet).

## Review fixes (v2)

An independent read-only review checked the plan against the code (2026-11-28). Every finding below was confirmed by the
reviewer in the code before it was reported; they win over the sections above.

1. **(Blocker) Row 1's Profile step needs the run core to see the slot.** Today `tickWindow` ends a digital step once
   `wantedRises >= digitalTimes` (default 2) and the judge passes (`DevRunCore.swift:1452-1460`), the step has
   `seconds: 3`, and nothing in a run can see `EnvisionProControl` (`DevRunCore` is a pure event machine; `DevSession`
   gets only the device and the driver). Fold in:
   - A core event `.profileSlot(Int?, tNs)`, fed from the published slot through a closure wired in `App.swift` (via
     `EnvisionProDevice`, which `DevSession` already has). `profileAtStart` is the last slot seen before the run starts;
     each attempt's `profile.atStart` / `atEnd` come from the slot events and their times. No extra Bragi reads at Go or
     at a step's end (no traffic in latency runs, no value arriving after the judge).
   - For a `profileBack` step the rises/judge early end is replaced by: at least one Profile rise, and a slot event equal
     to the run's start slot after the last rise. The step gets `seconds: 10`.
   - Title and detail carry placeholders (`{profileStart}`, `{profileCycle}`) that the core fills at run time from the
     description's slot names ("Green"; "blue, red, green"). The bundled `dev-script-full.json` keeps the placeholders
     literally, so the drift test compares like with like; a test checks the filled text.
   - `DevTemplate.validate` accepts `profileBack` on digital steps only.
   - With no start slot (read failed, or a device without a profile description) the step is today's "press twice,
     pad quiet" and its detail says the colour could not be checked.
   - Tests in `DevRunCoreTests`: two presses do not end the step, three do (green → blue → red → green); a slot event
     that arrives late still ends it; an unknown start slot falls back; the filled title.

2. **(Major) Cancel, Done, restore and recovery save the in-memory layout**, so merged lights would reach the owner's
   file (`cancelEditingLayout` saves `layoutBeforeEdit`, `EnvisionProDevice.swift:495`; `lockLayout` saves without an
   edit, `:547`; restore `:487`; recovery `:473`, `:476`; `writeUserLayout` only skips equal bytes,
   `ControlLayout.swift:321`). Fold in:
   - The encoder writes a light entry only when it differs from its merged default (placed, has a zone, or has a follow
     link), and writes `lights` only when at least one entry remains. An untouched merged layout encodes to the file's
     own bytes, which makes "loading never writes" true on every path.
   - A light's `label` (its name) is taken from the description at merge time and never stored, so a renamed light in a
     later description never leaves a stale name in the file.
   - Tests through the real paths: each owner fixture → load and merge → `writeUserLayout` gives `.unchanged`; Edit
     layout then Cancel, and Edit layout then Done without an edit, leave the file's bytes and mtime unchanged and add no
     backup. (The existing fixture tests decode with a bare `JSONDecoder` and never meet the merge; they stay, these are
     added.)

3. **(Major) One merge, applied at every loader.** Only launch uses `ControlLayout.load()` (`App.swift:31`); restore and
   recovery use `load(from:)` (`EnvisionProDevice.swift:482`, `:472`), reset uses `loadFromBundle()` (`:568`). The merge
   is one pure function, `ControlLayout.mergingDescribedLights(_ description:)`, applied in `load()`, `load(from:)` and
   `loadFromBundle()`, never inside `init(from:)` (so decode-only tests keep meaning what they say). After a reset or a
   restore the "Lights to place" list is full again at once.

4. **(Major) Every zone site, listed, plus a grep exit.** The first list missed sites that look a zone up with
   `control(id:)` or loop `controls`, so a light could not be selected, dragged or committed. Switched to zone items as
   well:
   - committing: `setZone` (refuses unknown ids, `EnvisionProDevice.swift:559-562`; every drag, resize, shape change and
     Reset zone goes `commitZone` → `setZone`);
   - picking and drawing in the editor: `ZoneEditModel.pick` (`ZoneEditModel.swift:181-183`) and `ZoneEditLayer`
     (`:76`, `:99`) get a new `ZoneDrawing.zoneDrawOrder` (zone items); `ZoneDrawing.drawOrder` stays buttons-only for the
     live hotspots and callouts (`ControllerView.swift:221`);
   - selection: `selectedZoneIDs`, `selectedZoneControls`, `toggleZoneSelection`, `addToZoneSelection`, the Follow-box
     names (`+ZoneSelection.swift:15`, `:18`, `:28`, `:36`, `:124-148`), `selectedZoneControl` (`+ZoneEditing.swift:15`),
     `ZoneEditBar.swift:111`;
   - live drag: `setLive` → `followers(of:)` (`+ZoneSelection.swift:236`), `liveFollowers` and `changedZones`
     (`+ZoneFollow.swift:112-129`), `mirrorLinePreview` (`:87-93`);
   - editor actions: `canAcceptZoneDrop` (`+ZoneEditing.swift:90`), `closeRedraw` (`:191`), the redraw side check
     (`:231`), the move start (`:269`), `draggedZone` and `reflectedAxes` (`:285`);
   - the follow model: `droppingBadFollows` (`ZoneFollowModel.swift:307-322`), `removeMirrorLine` (`:178-190`), `usedLines`,
     `descendants`, `index(of:)`, `setFollow`, `clearFollow`, and the early return in `applyingFollows` (`:356`), which
     must look at lights too.
   - **L1 exit:** a grep for `control(id:` and `.controls` in `Mapping/Zone*`, `Devices/EnvisionPro/*+Zone*` and
     `UI/Zone*`, each hit either switched to zone items or marked `// buttons only: …` in the code. The L1 tests drive
     the device API (`dropZone`, `zonePress` / `zoneDragged` / `zoneReleased`, the marquee, `commitZone`, Undo), not only
     the model.

5. **(Major) Bragi replies carry no property id**, so a late reply is credited to the next request. A reply is matched by
   source and the echoed command byte only (`EnvisionProControl.swift:111-113`), and the reply bytes hold no property
   (checked 2026-11-28: GET 0x0F, 0x6E and 0x0D all answer `01 01 02 00 <value le32>`). After a 0.6 s timeout `pending` is
   cleared and the next GET goes out at once; a late 0x6E reply (0–2) taken as the battery would light the critical level,
   a late sleep reply (1) taken as the slot would show red. Fold into L2:
   - after any timeout, wait 0.3 s and drop stray replies before the next request;
   - plausibility: a battery outside 0–1000 ‰ or a slot outside the description's slots is "no reading";
   - the press-triggered read: ~0.25 s after the release, and once more at ~1 s if the value has not moved (the delay
     between a press and the property changing was never measured; L3's on-screen check measures it and the numbers are
     corrected then);
   - tests with a fake `send` that answers late, answers twice and answers out of order.

6. **(Minor) "A button never follows a light" is enforced in `canFollow`** (`ZoneFollowModel.swift:249`), so
   `followFirst` / `setFollow` cannot make the link either, and `droppingBadFollows` (both arrays) drops a button → light
   link read from a file.

7. **(Minor) Dropping and listing lights.**
   - `ZoneListModel.dropped` sets label fields and a default circle (`ZoneListModel.swift:51-75`): for a light it sets no
     label fields and starts a pill 0.06 × 0.012 of the picture width; Reset zone on a light returns to that pill.
   - Mapping and Zones share `device.unplacedControls` (`ZoneListStrip.swift:22`, `ControllerView.swift:48`): keep
     `unplacedControls` buttons-only and add `unplacedLights` for the Zones strip's second group.
   - The edit-bar hint (`ZoneEditBar.swift:121`) must not read as "something is unfinished" just because lights wait in
     the list (lights are optional).

8. **(Minor) The press hook and the slot setter.** The release test is the learned binding:
   `mapping.isActive(profileButton, previous) && !mapping.isActive(profileButton, new)` (`ControlMapping.swift:187`),
   not bit 17. The slot setter checks `isActive` like `setBattery` (`EnvisionProControl.swift:251`), so a read that
   finishes after sleep cannot bring a value back. A failed or implausible read keeps the last value; leaving active
   clears it.

9. **(Minor) "Generic" stated honestly.** The description also names the read: `"profile": {"read": {"target": 9,
   "property": 110}, "button": "profile", "slots": […]}`, so the property and target are data, not a `BragiProperty`
   constant. Still device-specific in code, and said so: the Bragi channel itself (`EnvisionProControl`), and
   `DevBuiltins`' Profile-last ordering, which now takes the button id from the description instead of `"profile"`. The
   step text's colours come from the description's slot names.

10. **(Minor) `HostAudioState` has its own observer.** `CoreAudioVolumeObserver` serves one subscriber (`start` guarded by
    `running`, `stop` clears `onEvent`) and `DevSession` makes its own (`DevSession.swift:165`). `HostAudioState` creates a
    separate instance, hops each event to the main actor, and is tested with a fake `VolumeObserving`.

