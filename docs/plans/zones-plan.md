# Zones: every control draws where it really is

Status: plan v2 (2026-11-27): an independent read-only review against the code raised 18 findings (1 blocker, 11 major, 6 minor), all folded in below under "Review fixes (v2)"; where a section above disagrees with them, the fixes win. Mockup: `docs/mockups/zones.html` v4, **approved by the owner ("OK all", 2026-11-27)**:
A — a **Labels | Zones** switch inside Edit layout; B — overlapping zones allowed, shown in red, a click in an overlap goes to
the smaller zone; C — shapes circle, pill, rectangle, polygon (pill and rectangle turn; a polygon starts as 5 points; points
are dragged, added with **+**, removed with the red **×**, **Remove point** or Delete; at least three stay); D — zones not
placed yet wait in a list above the drawing and are dragged onto a view.

Owner's words that shape it: "allow to draw the zones where you are showing what to press. In some places it can be too
close to another one"; "or polygon"; "remember we are building this app for devices which will in different shapes and
different buttons. Any registered button will have own zone, when label was added and attached to what button zone, will
work same way we currently have"; "basically any added button during Learning creates zone list, where user drags those
zones into view and makes adjustment"; "allow to remove polygon points as well"; "add polygon with 5 as starting shape".
Rule: generic for any device — nothing about the SCUF (ids, counts, shapes) is built into the feature.

## Phases

| Phase | Title | Driver replacement? | Exit | Status |
|---|---|---|---|---|
| Z0 | Plan, independent review folded in | No | Review findings folded in below | ✅ done 2026-11-27 (18 findings, all folded in) |
| Z1 | Model: `Zone` on every control, lenient decoding, sanitized edits, geometry cache on the device, the "not placed" flag, save safety (no silent save failure, unreadable file kept aside, backup policy) | No | Tests green; an old layout file and the bundled one decode and re-encode byte-identically; a bad or NaN zone never loses the layout or blocks a save; un-zoned controls give today's geometry exactly (1e-9) | ✅ done 2026-11-27 (`58d083c`; 1186 tests) |
| Z2 | Drawing from zones: hotspot, lighting, trigger fill, stick dot, pulses, selection, click area, menu anchor, loupe, Developer focus, leader end; unplaced controls hidden | No | Tests green; with no zones drawn the screen looks as today (owner's layout); 125 Hz cost unchanged (geometry cached per layout) | ✅ done 2026-11-27 (`9352e9f`; 1202 tests; installed, screen unchanged) |
| Z3 | Zones editor: the switch, select, move, resize, turn, shape change, polygon points (+, ×, Delete, Remove point), Redraw outline, Reset zone, overlap line, Undo (button and ⌘Z, labels too) | No | Tests green on the pure editor model; installed app-only; every action seen working on screen | ✅ done 2026-11-27 (`2e04d92`, `bf71b39`; 1232 tests; on screen: select, move, polygon 5 points, × remove, + add, Undo, pill and turn, Redraw outline closed on the first point, too-close line; Cancel restored the layout byte for byte) |
| Z4 | The list: "not placed" zones above the drawing, drag onto a view, label lands in the near margin, Back to the list | No | Tests green; drag and drop seen working on screen | ✅ done 2026-11-27 (`48ba880`; 1254 tests; on screen: Back to the list → strip with the chip; drag onto Back → circle at the drop point, label in the left margin, strip gone; Cancel restored the layout byte for byte) |
| Z5 | Owner's look and adjustments (paddles first), results, docs, HANDOFF | No | Owner's OK; layout file backed up before and compared after each install | ✅ done 2026-11-27 (the owner drew 27 zones, "I tested it, and it is very good", and asked for part 2; their layout is the fixture `owner-layout-zones-2026-11-27.json`) |

Needs the owner's hands: Z5 (draw the zones they want), done. Part 2 (Z6–Z8) is below.

## Model (Z1)

`ControlLayout.Control` gains two optional fields (the synthesized Codable keeps old files and the bundled layout decoding):

```
zone: Zone?      // nil = today's zone: a circle of `radius` (or the default) at x, y; a pill when shape == "pill"
placed: Bool?    // nil or true = on its view; false = waiting in the list (view, x, y kept as its first placement)

struct Zone: Codable, Equatable {
  shape: Shape                 // circle | pill | rect | polygon
  cx, cy: Double               // centre, fractions of the view image's width / height (as x, y today)
  r: Double?                   // circle radius, fraction of the image width (as `radius` today)
  w, h: Double?                // pill / rect length and thickness, fractions of the image width
  rot: Double?                 // pill / rect turn, radians, clockwise in image pixels
  pts: [[Double]]?             // polygon corners, fractions of width / height
}
```

- **Lenient decoding:** `Zone.init(from:)` never throws. A malformed zone (unknown shape, missing size, fewer than three
  points, non-finite numbers) decodes as an invalid zone that is used as nil, with one log line. One bad zone must never
  make the layout fall back to the bundled one (today any decode error does that silently).
- **Geometry in pixels:** everything is computed in the view image's pixels (`ImageInfo` width / height), because x and
  y are fractions of different lengths. `ZoneGeometry` (pure, cached per layout value): `outline` (polygon in pixels;
  circle 32 points, stadium, rotated rectangle with small rounded corners drawn as a path), `box` (axis-aligned bounding
  box of the outline — the frame of the hotspot view, so frames, hit areas, menu anchors and accessibility frames stay
  axis-aligned), `centre` (circle/pill/rect: cx, cy; polygon: area centroid), `area`, `contains(point)`,
  `overlaps(other)` (edge intersection or one vertex inside the other) and `contains(other)` (all of other inside).
- **Effective zone:** `layout.zone(for: control)` returns `control.zone` when valid, else today's circle / pill from x, y,
  radius, shape. **Reset zone** sets `zone = nil`. For the SCUF nothing changes until the owner draws.
- **Generic overlap rule** (replaces the mockup's SCUF `NESTED` table): two zones of different controls on the same view
  are "too close" when they overlap and **neither contains the other**. A zone wholly inside another (a stick and its
  press) is nesting by design and never flagged. Cached; computed only while Edit layout → Zones is open.
- **Shape change:** fitted to the old outline's box: circle r = max(w, h)/2; pill w = max(w, 1.6 h), h = min; rect = box;
  polygon = **5 points** on the box's ellipse, one at the top (mockup v4).

## Drawing (Z2)

- `ZoneShape: Shape` draws a zone's outline (already rotated, in pixels) scaled into its box frame; used for fill,
  stroke, clip (trigger fill), `contentShape` (click area) and the learning / Developer pulses (`AnyShape` today).
- `ControllerSideView` (`ControllerView.swift` ≈188–279): frame and position from the zone box; sort by **area**, largest
  first, so a smaller zone is on top and wins a click in an overlap; controls with `placed == false` are not drawn.
- `HotspotView` (≈336–471): shape from `ZoneShape`; stick dot travel = 0.65 × half of the zone's smaller side, around the
  centre; trigger fill from the bottom of the box, clipped to the zone; coverage ring around the centre sized to the box;
  selection outline = the zone outline stroked (no `padding(-2)` distortion for polygons).
- Menu anchor (Mapping): box `minX, maxY + 4` (as today for circles). Developer focus: unchanged (by view); an unplaced
  control has no view to focus and its step shows the full grid.
- Loupe (`MagnifierView` ≈282–334): centred on the zone centre; zoom lowered when the zone box would overflow it.
- Leader (CalloutLayer `point(c)` ≈541, `leaderPoints` ≈666–677): the zone end is the **zone centre**, trimmed to where the
  line from the label meets the zone outline (today's circle-edge trim, generalized); `leaderTargetDx/Dy` are taken
  relative to the zone centre, so a leader follows its zone when the zone moves. Hand-placed leader corners stay where
  they are (as today).
- Performance: outlines, boxes, centres, areas and overlap are cached on the layout value (recomputed when the layout
  changes, never per 125 Hz frame); paths are built from cached pixel outlines.

## Editor (Z3)

- `LayoutEditor` gains `editTarget: .labels | .zones`, `zoneSelection: String?`, `selectedPoint: Int?`, `liveZone`
  (preview while dragging), `redraw` (points being clicked for Redraw outline), and `undoStack: [ControlLayout]`
  (covers labels and zones; cleared on begin, Cancel, Done and Reset). Pushed at the start of a drag and before every
  discrete action; ⌘Z (a `CommandGroup(replacing: .undoRedo)` active while editing) and an **Undo** button pop it.
- The edit bar (in `LayoutToolbar`'s editing branch) gets the **Labels | Zones** switch; in Zones: the selected control's
  name, Circle / Pill / Rectangle / Polygon, Redraw outline, Remove point (polygon), Reset zone, Back to the list, Undo.
- `ZoneEditLayer` in each side view's ZStack **above** the CalloutLayer, hit-testable only in Zones; in Zones the label
  layer's marquee and handles are off. Gestures use the existing `"callouts"` space and `toFraction`; a drag updates
  `liveZone` only and writes the layout once on release (no autosave churn, no backup flood — the store keeps 40).
- Handles (sizes in screen points, independent of zoom): circle — edge handle for r; pill / rect — length, thickness and a
  turn handle above; polygon — a handle per point, a **+** between points (tap inserts a point and starts dragging it), a
  red **×** beside the selected point (removes it; grey and inert at three points); Delete removes the selected point.
- Redraw outline: clicks add points (dashed preview); a click on the first point (or Return) closes it at ≥ 3 points; Esc
  cancels.
- Overlap line under the drawing while in Zones: "Too close: A and B; …" from the cached rule.
- Accessibility ids for automation: `zones.switch`, `zones.shape.<shape>`, `zones.zone.<id>`, `zones.handle.<kind>`,
  `zones.point.<i>`, `zones.removePoint`, `zones.undo`, `zones.list.<id>`.

## The list (Z4)

- A strip above the drawing in Edit layout → Zones, listing controls with `placed == false` by label; hidden when empty.
- Drag a chip onto a view: `.onDrag` on the chip, `.onDrop` on each `ControllerSideView` (the zoom view hosts the grid in
  its own `NSHostingView`, so a SwiftUI `DragGesture` cannot cross into it). The control is placed on that view as a
  circle of `defaultHotspotRadius` at the drop point; its label goes to the nearer margin at the drop height
  (`labelColumns` of that view when set, anchor trailing on the left / leading on the right), leader automatic.
- **Back to the list** sets `placed = false` (zone and label kept for when it is dropped again).
- While a control is not placed it is not drawn and cannot light; it still works for games and keeps its mapping.
- **Learning that adds a new button** (the owner's flow for new devices: each added button's zone goes into this list)
  needs an "Add a button" learn step that creates a layout control; learning today only binds existing controls. That
  belongs to the multi-device work and is not in this build; the list, the flag and the drop are what it will use.

## Tests

`ZoneTests` (lenient decode incl. bad shapes and short polygons; round trip; old file without zones; the bundled layout
unchanged; geometry: outline / box / centre / area for each shape and turns; contains / overlaps / containment; shape
change incl. polygon = 5 points; generic overlap rule — partial overlap flagged, nesting not) · `LayoutTests` round trip
with `zone` and `placed` · drawing helpers (anchor, leader trim to outline, area order, unplaced hidden) · editor model
(undo stack across labels and zones, point add / remove limits, redraw close rule, Reset zone) · `RealSupportFolderTests`
stays green (no new files under the owner's folder; tests never call `beginEditingLayout` on a real-folder device).

## Safety

Before every install: copy `envision-pro-layout.json` and `envision-pro-mapping.json` to the rollback folder and compare
after the relaunch; no `before-edit` file may be left behind. A rollback to an app before zones keeps working: it ignores
`zone` / `placed` (but a save from it drops them; the layout backups keep them).

## Review fixes (v2) — these win over the sections above

1. **Save safety (blocker).** Every zone edit goes through `Zone.sanitized()`: any non-finite number keeps the previous
   zone; a polygon centroid falls back to the mean of its points when its area is below 1e-9 px². `saveAsUserLayout`
   returns success; `lockLayout` clears the before-edit snapshot only on success, otherwise it logs "Layout could not be
   saved" and keeps the snapshot. Test: a zone holding NaN never blocks a save.
2. **Leader start for an un-zoned control keeps today's exact formula** (`centre + unit × 0.9 × radius × width`, pills
   included). A drawn zone starts at 0.9 × the distance from its centre to where the ray meets its outline.
3. **One anchor for everything that read `c.x`/`c.y`:** `layout.anchor(of:)` (the effective zone centre in fractions; equal
   to x, y for an un-zoned control) replaces `c.x`/`c.y` in CalloutLayer (`point(c)`, `freePoint`, column stacking,
   `targetPoint`, `moveTarget` stores the offset from the anchor, presets), MagnifierView and the menu anchor. `freePoint`'s
   default drop below uses the zone box's bottom (exactly `r·W/H` for an un-zoned control).
4. **Shared view geometry:** a `ViewGeometry` (origin, size, toFrame, toFraction, image scale) used by CalloutLayer and
   ZoneEditLayer; the side view's ZStack is named `"side.<side>"` and zone gestures run in that space.
5. **Zones mode owns the clicks:** CalloutLayer is hit-testable only when `editTarget == .labels`; ZoneEditLayer has a
   full-frame clear background (deselect, Redraw clicks) and picks the clicked zone from the cached `contains`, smallest
   area first.
6. **Redraw:** `editor.$editTarget` is merged into `editorForward`; the list strip and ZoneEditLayer observe the editor;
   `liveZone` is drawn only by ZoneEditLayer and the dragged control's hotspot is hidden during the drag.
7. **Undo by bursts:** while editing, `layout.didSet` pushes `oldValue` when no burst is open; a burst closes when the 0.4 s
   autosave fires, so one drag (or one align across views) is one undo step. Undo sets `isUndoing` so it does not push.
   The stack is cleared on begin, Cancel, Done, `restoreLayout` and `recoverInterruptedEditIfNeeded`.
8. **Reset layout is undoable** (pushed, the stack is kept) and shown only in Labels; Zones has Reset zone only.
9. **Backups:** while editing, only the first save of a session writes a backup (the state before the edit), and Done
   writes one more; the first build with zones also writes a pinned copy "layout before zones" that the Restore menu
   always lists.
10. **Geometry cache on the device:** `private(set) var zoneGeometry: [String: ZoneGeometry]`, rebuilt in `layout.didSet`
    and passed to the views. No stored properties are added to the Codable types.
11. **Dropping from the list:** `.onDrop(of: [.plainText])` on the side view's GeometryReader ZStack (not the whole column,
    which has the title above); payload `gdhub.zone:<id>`, accepted only for an unplaced control. A drop sets `view`, `x`,
    `y` to the drop point and clears `radius`, `zone`, `placed` (to nil), `labelSide`, `labelDx/Dy`, `leader`,
    `leaderTarget*`, `leaderEnd*`, then puts the label in the near margin (`labelX/Y/Anchor`).
12. **Unplaced controls everywhere:** the list strip is also shown in **Mapping**, and a click on a chip opens that control's
    menu at the chip; guided Learn shows "Not on the drawing yet" in the loupe for an unplaced control; `DevFocus` skips
    unplaced controls and the step text says "not on the drawing".
13. **Model details:** `Zone` is `Hashable` (Control is); `Zone.init(from:)` uses `try? decoder.container(keyedBy:)` so
    `"zone": "circle"` or `"zone": []` cannot throw; an invalid zone is **omitted when encoding** (dropped at the next save,
    still in the backups). A layout that fails to decode is copied to `layout-backups/unreadable <date>.json` and logged
    before the bundled layout is used. An un-zoned layout re-encodes byte-identically (nil optionals omitted, sorted keys).
14. **Shapes drawn natively:** circles with `Path(ellipseIn:)`, pills as a rotated capsule path, rectangles as a rotated
    rounded rectangle; polygon outlines are used only for contains, overlap and area (and for drawing polygons). The legacy
    pill is w = 4r, h = 2r, both fractions of the width.
15. **Polygon centring:** the stick dot, the coverage ring and the paused glyph are offset by (centroid − box midpoint).
16. **Keys as Layout-menu commands** (the app has no focus target for keys): "Remove point" (⌫), "Undo" (⌘Z, replacing
    the undo/redo group, enabled only while editing with a non-empty stack — the app has no editable text fields), "Close
    outline" (Return), "Cancel outline" (Esc).
17. **Generic:** zone code keys only by `Side.rawValue` and `images.info(for:)`, never switches on a `Side` case and never
    names a control id. The fixed four views and the `envision-pro-layout.json` name stay as they are (multi-device work).
18. **Tests added:** a fixture copy of the owner's layout (taken by the install backup, never read from the real folder)
    decodes and re-encodes byte-identically; `load()` with a malformed zone returns the user's layout; a NaN zone still
    saves; legacy equivalence for every bundled control (frame, position, menu anchor, leader start, `freePoint`, columns)
    to 1e-9; undo coalescing (one drag = one step; align across two views = one step); a drop clears the old leader fields;
    DevFocus with an unplaced control; all controls unplaced → nothing drawn, all listed; backup count after 50 actions.

---

# Part 2: follow, mirror lines, turning polygons, several zones, Align (mockups v5–v8)

Approved by the owner on 2026-11-27 ("OK all" on `docs/mockups/zones-v8.html`; v5, v6 and v7 are its steps). Owner's words:
"These zones will follow this shape, size, and style. Some zones follow one zone, but in reverse (mirror) order, e.g. paddle.
Allow rotating zones, like a pill and a rectangle. Allow to align zones as well."; "have mirror, maybe we can have as well
position. It follows shape position vertical or horizontal or both"; "allow to set mirror axis X and Y, it can be multiple X
or Y axis as well"; "allow to choose which axis to use". Decisions E–H: **E** follow is a lasting link (Unlink frees it);
**F** X = a vertical line (mirrors left ↔ right), Y = a horizontal line (mirrors top ↕ bottom), any number per picture, a
Middle line to start with; **G** several zones by Shift-click or a box dragged on empty space; **H** pills, rectangles and
polygons turn.

## Phases (part 2)

| Phase | Title | Driver replacement? | Exit | Status |
|---|---|---|---|---|
| Z6 | Model: follow link, mirror lines, propagation, polygon turning, align maths | No | The tests listed in review fix 15 green; old layouts decode and re-encode unchanged | ✅ done 2026-11-27 (1288 tests; the owner's 27 drawn zones read and write back byte for byte; "picture edges" is the mirrorV value `@picture-edges`; line ids never reused within a run) |
| Z7 | Editor: Shift-click and box selection, Align menu for zones, the Follow box, mirror lines drawn/added/dragged/removed, lines in use lit, follower = move only + Unlink, polygon turn handle | No | Installed app-only; every action seen working on screen; Cancel restores the layout byte for byte | ✅ done 2026-11-27 (1309 tests; on screen: mirror lines added / dragged / removed, close tags stack, + line goes on the selected line's picture, polygon turn handle + Undo, box selection, Layout-menu Align moves zones only + Undo, Follow the first selected, follower dashed with summary + Unlink in row 1, leader turn turns the follower and one Undo restores both, drawing no longer jumps when the rows or the Too close line change; Cancel restored the layout byte for byte. Not seen on screen: the pop-up menus (Follows, mirror selects, Position, Align ▾) and Shift-click, which background control cannot open or hold; covered by tests) |
| Z8 | Owner draws, results, docs | No | Owner's OK | ✅ done 2026-11-28 ("it works and I finished"; 31 zones, 18 following: the d-pad on Left, profile and G2–G5 on G1, A / B / Y on X, the right stick on the left one, and mirrored across a picture's Middle: Menu ↔ View, SAX, LB / RB, LT / RT, both paddle pairs; no mirror lines of their own added, position off everywhere; layout backed up in the rollback folder and kept as the fixture `owner-layout-follows-2026-11-28.json`, whose links survive and still work) |

## Model (Z6)

- `Control.follow: ZoneFollow?` — `{ of: controlId, mirrorV: lineId?, mirrorH: lineId?, position: none|vertical|horizontal|both,
  anchor: [x, y]? }` (anchor = the leader's centre, image fractions, at the last sync; used for the keep-the-distance move).
  Lenient decoding like `Zone` (a bad follow decodes as nil; never fails the layout).
- `ControlLayout.mirrorLines: [String: [MirrorLine]]?` keyed by `Side.rawValue`; `MirrorLine { id, axis: vertical|horizontal,
  at (fraction of the picture's width for vertical, height for horizontal), name }`. Absent for a picture = one implicit
  vertical **Middle** at 0.5 (id `<side>.middle`), written out the first time any line on that picture is edited. Generic:
  nothing names a control or a side case.
- **Derive** (pure): a follower's zone = the leader's shape, size and turn; `mirrorV` flips left ↔ right, `mirrorH` flips
  top ↕ bottom (turn negated when exactly one is set; polygon points flipped about the centroid).
- **Place** (pure): on a followed axis (vertical axis for `position` vertical / both, horizontal for horizontal / both): with a
  mirror line on that axis the follower's centre is the exact reflection of the leader's centre across the line
  (`2·at − c`); without one it moves by the leader's move since `anchor` (keeps its distance). Non-followed axes keep the
  follower's own coordinate.
- **Propagate** after every layout change that touches a leader or a line: followers of a changed zone (and their followers,
  in order) are re-derived and re-placed; a follow that would create a loop is refused. Followers on another picture
  follow shape and offset only (a line belongs to one picture).
- **Polygon turning:** rotate points about the centroid (pixel space).
- **Align (pure, pixel space, zones of the first selected zone's picture only):** Left / Right / Top / Bottom edges, Centres
  (vertical line) / Centres (same row) through the first, Distribute horizontally / vertically, Mirror positions across the
  picture's first vertical line (two zones, one-time), Same size as the first (one-time copy of shape and size). Followers
  that are moved re-sync their `anchor`; leaders that move propagate.

## Editor (Z7)

- Selection: Shift-click adds/removes; a box dragged on empty space selects every zone inside it (as for labels); one zone
  selected = today's tools; several = "N zones (first: X)" + **Align ▾** + **Follow the first selected** with the mirror
  selects and Position.
- **Follow box** (one zone selected): Follows ▾ (any other placed zone except its own followers) · Mirror left ↔ right across
  ▾ (none + the picture's vertical lines) · Mirror top ↕ bottom across ▾ (none + horizontal lines) · Position ▾; disabled
  until a leader is chosen; a follower shows "Follows X, mirrored ↔ across Middle, position both" and **Unlink**; its shape
  tools are hidden, it can only be moved; its outline is dashed; a selected leader shows its followers dashed blue.
- Mirror lines: **+ ↔ line**, **+ ↕ line** in the Zones row (added to the selected zone's picture, else the first visible);
  drawn dashed purple across the picture with a tag; drag the tag to move; click the tag to select (**Remove line**); lines
  used by the selected zone are bright and tagged "(used)". Only shown while editing zones.
- Turn handle on polygons (blue, above the box).
- Accessibility ids: `zones.follow`, `zones.mirrorV`, `zones.mirrorH`, `zones.position`, `zones.unlink`, `zones.followFirst`,
  `zones.align`, `zones.addLineV`, `zones.addLineH`, `zones.line.<id>`, `zones.removeLine`, `zones.handle.turn` (polygons too).
- Undo covers all of it (one step per action / drag).

## Review fixes (part 2) — these win over the part-2 sections above

An independent read-only review against the code (2026-11-27) raised 2 blockers, 11 major and 6 minor findings; all
folded in here.

1. **Lenient decoding (blocker).** `follow` uses `@LenientFollow` (the `LenientZone` pattern: missing key, `null` or an invalid
   value → nil; nil never written). `ZoneFollow.init(from:)` never throws; valid only when `of` is non-empty and not the
   control's own id, and `anchor` is nil or two finite numbers. `mirrorLines` uses `@LenientLines`: each picture's array is
   read element by element with `try?`; a bad line is dropped (one log line); kept only with a finite `at` in 0…1 and a
   unique id. A layout without either field re-encodes byte-identically.
2. **One propagation function, explicit callers (blocker).** `ControlLayout.applyingFollows(old:explicit:) -> ControlLayout`
   (pure): changed controls = those whose effective zone, view, `placed` or `follow` differ, plus followers of any moved
   or removed line; their descendants are walked in **topological order** and each is placed once; controls in
   `explicit` (changed by the action itself) are not re-placed — their `anchor` is re-synced to their leader's new
   centre. Callers: `updateControl` (cheap check on the one changed control) and a new `editLayout { inout l in … }` used
   by Align, Follow/Unlink and line add/move/remove — each builds the whole result on a copy and assigns `layout` once
   (one undo step, one autosave). **Never** from `didSet`, undo, Cancel, restore, reset, recovery or a view callback:
   those put back a snapshot that is already consistent.
3. **Place axes:** Position horizontal or both → x = `2·mirrorV.at − leader.x` when `mirrorV` is set, else `follower.x +
   (leader.x − anchor.x)`; Position vertical or both → the same for y with `mirrorH`. Lines are looked up only in
   `mirrorLines[follower.view]`; a line on another picture or a missing one counts as none.
4. **Anchor lifecycle:** set to the leader's centre (follower not moved) when linked, when its Position or mirror selects
   change, when it or its leader is dropped from the list, and when its leader changes picture. A dropped follower is
   re-derived (shape at the drop point) in the same write. A leader sent Back to the list: followers stay and keep the
   link; unplaced followers are skipped. A link to an id not in the layout counts as none; the Follow box shows "Follows
   (missing)" with Unlink.
5. **Align with followers:** on an axis a follower follows, Align leaves it out (no reference, not moved) and the hint says
   "N followers kept: they follow X"; on axes it does not follow it is moved and goes in `explicit`. "Same size as the
   first" skips followers. "Mirror positions" refuses when the second zone follows the first.
6. **Dragging a follower:** axes reflected across a line are locked; delta and unfollowed axes move freely (a delta axis
   keeps the new hand offset).
7. **Pairs on two pictures** (LT/RT, LB/RB, SAX left/right are on the Left side and Right side pictures): the left ↔ right
   mirror select also offers **"picture edges"** when the leader is on another picture: x = 1 − leader.x (fractions),
   shape flipped. Sizes and polygon offsets are copied in pixels (`r_f = r_l·W_l/W_f`); delta moves are leader fractions
   applied to the follower's fractions. (A small addition to mockup v8 that the owner's own example needs.)
8. **Loops:** loop checks and propagation keep a visited set; at load any link in a cycle (or to itself) is dropped with a
   log line; Follows ▾ leaves out all descendants; Follow the first selected reports refused links.
9. **Live followers while dragging:** `liveZones: [String: Zone]` = the dragged zone plus `applyingFollows` on a copy;
   hotspots of every id in it are hidden; line drags use `liveLine` and write once on release.
10. **Menu Align:** Layout-menu Align (⌘⌥1–8) goes to zone Align when `editTarget == .zones`; CalloutLayer ignores
    `alignRequest` in Zones.
11. **Lines bookkeeping:** any write to a picture's lines first writes the implicit Middle out; a present-but-empty list
    means no lines (never drop empty arrays); removing a line clears `mirrorV`/`mirrorH` on its users in the same write;
    new ids `<side>.line<N>`, N one above the highest ever used on that picture, never reused.
12. **Line tags inside the frame:** vertical-line tags inside the top edge of the image; horizontal-line tags inside the right
    gutter when there is one, else inside the image's right edge; `ZoneEditModel.hit` gains `.line(id)` after the selected
    zone's handles and before zones; lines drawn above zones and below handles.
13. **Selection model:** `zoneSelection: [String]` (ordered; first = reference); `selectedZoneControl` only when exactly one;
    `selectedLine: String?` exclusive with zones; undo and `switchTarget` clear the line selection, the box and
    `liveZones`, and drop ids no longer placed; Shift read once in `zonePress` (`NSEvent.modifierFlags`, passed in as a
    parameter for tests); an empty press moving past `dragSlop` becomes `zoneMarquee` (side space); release selects zones
    whose box intersects it, Shift adds; an empty click deselects only without Shift; no box while redrawing.
14. **Minor:** `position` uses a case `.off` (raw `"none"`); the mirror and Position selects are **hidden** until a leader is
    chosen (owner's rule: hidden, not greyed); polygon turn handle `turnGap` above the box top, angle about the centroid at
    press applied to the start points in pixels; reflections outside the picture are not clamped (the hint says "outside
    the picture"); the Follow box, the Align / Follow-the-first controls and the + line buttons get a second Zones row;
    accessibility ids also `zones.align.<action>`, `zones.selectionCount`, `zones.lineTag.<id>` and an accessibility
    action "Add to selection" on zones.
15. **Tests (Z6 exit):** bad follow / bad lines decode without losing the layout; loops and self-links dropped; no-new-field
    layout re-encodes byte-identically, and a fixture with an empty line list too; reflection exact; after 200 leader moves
    the follower within 1e-9; mirroring twice is identity; one flip negates a pill's turn; polygon flip keeps centroid and
    area; polygon turn keeps the centroid; chain A→B→C with A and B changed → explicit wins; one write per action (undo
    stack +1, layout assigned once); undoing a leader drag restores follower and anchor; Cancel restores the file byte for
    byte, lines included; no propagation on undo / restore / reset; leader dropped or changing picture moves no follower;
    a dropped follower is re-derived; removing a line clears its users; Middle written on first line edit; Align with a
    follower moves it once; across pictures sizes copied in pixels; menu Align in Zones does not move labels; line tags hit
    before zones.
