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
| Z1 | Model: `Zone` on every control, lenient decoding, sanitized edits, geometry cache on the device, the "not placed" flag, save safety (no silent save failure, unreadable file kept aside, backup policy) | No | Tests green; an old layout file and the bundled one decode and re-encode byte-identically; a bad or NaN zone never loses the layout or blocks a save; un-zoned controls give today's geometry exactly (1e-9) | ✅ done 2026-11-27 (`09db139`; 1186 tests) |
| Z2 | Drawing from zones: hotspot, lighting, trigger fill, stick dot, pulses, selection, click area, menu anchor, loupe, Developer focus, leader end; unplaced controls hidden | No | Tests green; with no zones drawn the screen looks as today (owner's layout); 125 Hz cost unchanged (geometry cached per layout) | ✅ done 2026-11-27 (`99373d4`; 1202 tests; installed, screen unchanged) |
| Z3 | Zones editor: the switch, select, move, resize, turn, shape change, polygon points (+, ×, Delete, Remove point), Redraw outline, Reset zone, overlap line, Undo (button and ⌘Z, labels too) | No | Tests green on the pure editor model; installed app-only; every action seen working on screen | ✅ done 2026-11-27 (`e711de1`, `e47c9b2`; 1232 tests; on screen: select, move, polygon 5 points, × remove, + add, Undo, pill and turn, Redraw outline closed on the first point, too-close line; Cancel restored the layout byte for byte) |
| Z4 | The list: "not placed" zones above the drawing, drag onto a view, label lands in the near margin, Back to the list | No | Tests green; drag and drop seen working on screen | ✅ done 2026-11-27 (`8441c70`; 1254 tests; on screen: Back to the list → strip with the chip; drag onto Back → circle at the drop point, label in the left margin, strip gone; Cancel restored the layout byte for byte) |
| Z5 | Owner's look and adjustments (paddles first), results, docs, HANDOFF | No | Owner's OK; layout file backed up before and compared after each install | ▶ current |

Needs the owner's hands: Z5 (draw the zones they want). Everything else is mine.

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
