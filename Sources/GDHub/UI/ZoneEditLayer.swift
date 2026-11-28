import SwiftUI

/// Edit layout, Zones: the drawing of every zone of one view, the selected zone's handles, and the one press / drag gesture
/// that edits them. It sits above the label layer in the side view's ZStack and exists only while editing with Zones
/// showing, so it is the only thing that takes the clicks then (an empty click deselects, in Redraw it adds a corner).
///
/// One `DragGesture` on a full-frame clear background does all the picking by `ZoneEditModel.hit` (the selected zone's red
/// ×, handles, points and + marks, then the smallest zone under the pointer, from the cached geometry); the drawn handles
/// and zones are only there to be seen and to be accessibility elements (`allowsHitTesting(false)`). The gesture runs in
/// the side view's named space (`ZoneEditLayer.spaceName`) and is turned into image pixels with `ViewGeometry`. A drag only
/// updates `editor.liveZone` (drawn here); the layout is written once on release, through `device.commitZone`.
struct ZoneEditLayer: View {
    let side: ControlLayout.Side
    let layout: ControlLayout
    /// Where the view image sits inside the framed area and how big it is drawn (shared with the label layer).
    let view: ViewGeometry
    let frameSize: CGSize
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor
    /// What the controller's lights show now, by light id: the colour a placed light is filled with here.
    var lightPaints: [String: LightPaint] = [:]
    /// The name of the light under the pointer, shown as a tooltip (the selected light has its name drawn above it).
    @State private var hoverName: String?

    typealias Metrics = ZoneEditModel.Metrics

    /// The name of the coordinate space of this view's ZStack.
    static func spaceName(_ side: ControlLayout.Side) -> String { "side.\(side.rawValue)" }

    private static let blue = Color(red: 0.30, green: 0.62, blue: 1.0)
    private static let red = Color(red: 1.0, green: 0.36, blue: 0.36)
    private static let amber = Color(red: 1.0, green: 0.69, blue: 0.125)
    private static let handleStroke = Color(red: 0.11, green: 0.31, blue: 0.85)
    private static let yellow = Color(red: 1.0, green: 0.85, blue: 0.54)
    private static let lightBlue = Color(red: 0.50, green: 0.70, blue: 1.0)
    private static let linePurple = Color(red: 0.78, green: 0.49, blue: 1.0)
    private static let lineBright = Color(red: 0.94, green: 0.82, blue: 1.0)
    private static let tagOff = Color(red: 0.23, green: 0.16, blue: 0.31)
    private static let tagOn = Color(red: 0.36, green: 0.24, blue: 0.48)

    // MARK: Coordinates

    private var info: ControlLayout.ImageInfo { layout.images.info(for: side) }
    private var scale: CGFloat { view.imageScale(info) }

    /// Image pixels to the frame (screen points).
    private func frame(_ px: CGPoint) -> CGPoint { CGPoint(x: view.originX + px.x * scale, y: view.originY + px.y * scale) }

    /// The control's zone as it is drawn now: the cache's, or the live one while it is being dragged.
    private func geometry(_ c: ControlLayout.Control) -> ZoneGeometry {
        if let live = editor.liveZones[c.id] ?? editor.liveZone.flatMap({ $0.id == c.id ? $0.zone : nil }) {
            var m = c
            m.zone = live
            return ZoneGeometry(control: m, in: layout)
        }
        return ZoneDrawing.geometry(of: c, layout: layout, cache: device.zoneGeometry)
    }

    // MARK: Gesture

    /// A press, drag and release of one pointer; the work is the device's (`zonePress`, `zoneDragged`, `zoneReleased`).
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.spaceName(side)))
            .onChanged { v in
                if !editor.zoneGestureActive {
                    editor.zoneGestureActive = true
                    device.zonePress(at: v.startLocation, side: side, view: view, frameSize: frameSize)
                } else {
                    device.zoneDragged(to: v.location, side: side, view: view)
                }
            }
            .onEnded { v in
                if editor.zoneGestureActive { device.zoneReleased(at: v.location, side: side, view: view) }
                editor.zoneGestureActive = false
            }
    }

    // MARK: Body

    var body: some View {
        let controls = ZoneDrawing.zoneDrawOrder(layout: layout, side: side, cache: device.zoneGeometry)
        // A light is never "too close" (the model leaves lights out of it); the filter keeps it so on any path.
        let bad = Set(device.zoneTooClose.flatMap { [$0.0, $0.1] }.filter { layout.zoneItem(id: $0)?.isLight != true })
        let selectedIDs = Set(device.selectedZoneIDs)
        let single = device.selectedZoneControl
        let followersOfSelected = Set(single.map { c in layout.followers(of: c.id).map(\.id) } ?? [])
        let redrawing = editor.redraw
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .frame(width: frameSize.width, height: frameSize.height)
                .gesture(pressGesture)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hoverName = lightHover(at: p)
                    case .ended: hoverName = nil
                    }
                }
                .help(hoverName ?? "")
                .accessibilityHidden(true)
            ForEach(controls.filter { !selectedIDs.contains($0.id) }) { c in
                zoneView(c, selected: false, red: bad.contains(c.id), ofSelectedLeader: followersOfSelected.contains(c.id))
            }
            ForEach(controls.filter { selectedIDs.contains($0.id) }) { c in
                zoneView(c, selected: true, red: bad.contains(c.id), ofSelectedLeader: false)
            }
            // The selected lights' names, above them (choice C: the others show theirs on hover).
            lightNames(controls.filter(\.isLight), selected: selectedIDs)
            // Mirror lines: above the zones, below the handles.
            lines()
            // A follower has no handles: only its move.
            if let c = single, c.follow == nil, redrawing == nil, controls.contains(where: { $0.id == c.id }) { handles(c) }
            if let m = editor.zoneMarquee, m.side == side { marqueeBox(m.rect) }
            if let r = redrawing, layout.zoneItem(id: r.id)?.view == side {
                redrawOverlay(r.points)
            }
        }
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
    }

    // MARK: Zones

    @ViewBuilder
    private func zoneView(_ c: ControlLayout.Control, selected: Bool, red: Bool, ofSelectedLeader: Bool) -> some View {
        let g = geometry(c)
        let f = ZoneDrawing.hotspotFrame(g, in: view)
        let shape = ZoneShape(geometry: g)
        let light = c.isLight
        // A light: dashed amber outline (blue when selected), filled with its colour at half strength, dark at a quarter when unlit.
        let lightFill = ZoneDrawing.lightEditFill(lightPaints[c.id])
        let stroke = selected ? Self.blue : (ofSelectedLeader ? Self.lightBlue : (light ? Self.amber : (red ? Self.red : Color.white.opacity(0.6))))
        let fill: Color = light
            ? (lightFill.color.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? Color.black).opacity(lightFill.opacity)
            : (selected ? Self.blue.opacity(0.22) : (red ? Self.red.opacity(0.2) : Color.white.opacity(0.08)))
        // A zone that follows another, the followers of the selected leader and every light are outlined dashed.
        let dash: [CGFloat] = (light || c.follow != nil || ofSelectedLeader) ? [4, 3] : []
        let access = ZoneDrawing.zoneAccessibility(c)
        ZStack {
            shape.fill(fill)
            shape.stroke(stroke, style: StrokeStyle(lineWidth: selected ? 2 : 1.2, dash: dash))
        }
        .frame(width: f.width, height: f.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(access.label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(access.id)
        .accessibilityAction(.default) { device.selectZone(c.id) }
        .accessibilityAction(named: "Add to selection") { device.addToZoneSelection(c.id) }
        .allowsHitTesting(false)
        .position(x: f.midX, y: f.midY)
    }

    // MARK: Lights

    /// The name of each selected light above it (and above its turn handle, when it has one).
    @ViewBuilder
    private func lightNames(_ lights: [ControlLayout.Control], selected: Set<String>) -> some View {
        ForEach(ZoneDrawing.lightsNamed(lights, selected: selected)) { c in
            let g = geometry(c)
            let f = ZoneDrawing.hotspotFrame(g, in: view)
            let at = ZoneDrawing.lightNameCentre(zoneFrame: f, hasTurnHandle: c.follow == nil && editor.redraw == nil,
                                                 frameSize: frameSize)
            Text(c.label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.886, blue: 0.659))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color(red: 0.169, green: 0.141, blue: 0.09), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Self.amber.opacity(0.7), lineWidth: 1))
                .fixedSize()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .position(at)
        }
    }

    /// The light under the pointer, for the tooltip.
    private func lightHover(at p: CGPoint) -> String? {
        ZoneEditModel.lightHoverName(at: p, view: view, info: info, side: side, layout: layout, cache: device.zoneGeometry,
                                     selected: Set(device.selectedZoneIDs))
    }

    // MARK: Selection box

    private func marqueeBox(_ r: CGRect) -> some View {
        Rectangle()
            .fill(Self.blue.opacity(0.12))
            .overlay(Rectangle().stroke(Self.blue, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Mirror lines

    /// Every mirror line of this picture, dashed purple across the image, each with its tag. The lines the selected zone
    /// uses and the selected line are bright; a used line's tag says "(used)". A line being dragged is drawn at its live place.
    @ViewBuilder
    private func lines() -> some View {
        let tags = device.lineTags(side: side, view: view, frameSize: frameSize)
        let used = device.usedLineIDs
        ForEach(layout.lines(on: side)) { line in
            let at = editor.liveLine.flatMap { $0.id == line.id ? $0.at : nil } ?? line.at
            let bright = used.contains(line.id) || editor.selectedLine == line.id
            let col = bright ? Self.lineBright : Self.linePurple
            Path { p in
                if line.axis == .vertical {
                    let x = view.originX + CGFloat(at) * view.imgW
                    p.move(to: CGPoint(x: x, y: view.originY))
                    p.addLine(to: CGPoint(x: x, y: view.originY + view.imgH))
                } else {
                    let y = view.originY + CGFloat(at) * view.imgH
                    p.move(to: CGPoint(x: view.originX, y: y))
                    p.addLine(to: CGPoint(x: view.originX + view.imgW, y: y))
                }
            }
            .stroke(col, style: StrokeStyle(lineWidth: bright ? 2 : 1.2, dash: [6, 4]))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(line.axis == .vertical ? "Vertical" : "Horizontal") mirror line \(line.name)")
            .accessibilityIdentifier("zones.line.\(line.id)")
            if let tag = tags.first(where: { $0.id == line.id }) {
                let on = bright
                Text(tag.text)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.94, green: 0.88, blue: 1.0))
                    .frame(width: tag.frame.width, height: tag.frame.height)
                    .background(on ? Self.tagOn : Self.tagOff, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(col, lineWidth: 1))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Mirror line \(line.name)")
                    .accessibilityAddTraits(editor.selectedLine == line.id ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("zones.lineTag.\(line.id)")
                    .accessibilityAction(.default) { device.selectLine(line.id) }
                    .allowsHitTesting(false)
                    .position(x: tag.frame.midX, y: tag.frame.midY)
            }
        }
    }

    // MARK: Handles

    private func handleTitle(_ h: ZoneEditModel.Handle) -> String {
        switch h {
        case .radius: return "Size handle"
        case .length: return "Length handle"
        case .thickness: return "Thickness handle"
        case .turn: return "Turn handle"
        }
    }

    @ViewBuilder
    private func handles(_ c: ControlLayout.Control) -> some View {
        let g = geometry(c)
        switch g.zone.shape {
        case .circle, .pill, .rect:
            let pos = ZoneEditModel.handlePositions(of: g, turnGap: Double(Metrics.turnGap / max(scale, 1e-9)))
            if g.zone.shape != .circle, let turn = pos[.turn] {
                // The stem from the zone's top edge to the turn handle.
                let z = g.zone, hh = z.h * Double(g.imageSize.width) / 2
                let top = CGPoint(x: Double(g.centre.x) + hh * sin(z.rot), y: Double(g.centre.y) - hh * cos(z.rot))
                Path { p in
                    p.move(to: frame(top))
                    p.addLine(to: frame(turn))
                }
                .stroke(Self.blue, lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            ForEach(ZoneEditModel.Handle.allCases, id: \.self) { h in
                if let at = pos[h] { handleDot(h, at: frame(at)) }
            }
        case .polygon:
            polygonHandles(g)
            // The turn handle floats above the polygon's box over its centroid; a drag turns the points about the centroid.
            let pos = ZoneEditModel.handlePositions(of: g, turnGap: Double(Metrics.turnGap / max(scale, 1e-9)))
            if let turn = pos[.turn] {
                Path { p in
                    p.move(to: frame(CGPoint(x: turn.x, y: g.box.minY)))
                    p.addLine(to: frame(turn))
                }
                .stroke(Self.blue, lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                handleDot(.turn, at: frame(turn))
            }
        }
    }

    private func handleDot(_ h: ZoneEditModel.Handle, at p: CGPoint) -> some View {
        let r = Metrics.handleRadius
        return Circle()
            .fill(h == .turn ? Self.blue : Color.white)
            .overlay(Circle().stroke(h == .turn ? Color.white : Self.handleStroke, lineWidth: 1.5))
            .frame(width: 2 * r, height: 2 * r)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(handleTitle(h))
            .accessibilityIdentifier("zones.handle.\(h.rawValue)")
            .allowsHitTesting(false)
            .position(p)
    }

    @ViewBuilder
    private func polygonHandles(_ g: ZoneGeometry) -> some View {
        let pts = g.outline.map { frame($0) }
        let mids = ZoneEditModel.midpoints(of: pts)
        // + between consecutive points: a press inserts a point there and drags it.
        ForEach(mids.indices, id: \.self) { i in
            ZStack {
                Circle().fill(Color(red: 0.09, green: 0.16, blue: 0.25))
                Circle().stroke(Self.blue, lineWidth: 1)
                Text("+").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(red: 0.84, green: 0.91, blue: 1.0))
            }
            .frame(width: 2 * Metrics.addRadius, height: 2 * Metrics.addRadius)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Add a point after point \(i + 1)")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("zones.add.\(i)")
            .accessibilityAction(.default) { device.insertPoint(after: i) }
            .allowsHitTesting(false)
            .position(mids[i])
        }
        ForEach(pts.indices, id: \.self) { i in
            let on = editor.selectedPoint == i
            Circle()
                .fill(on ? Self.blue : Color.white)
                .overlay(Circle().stroke(on ? Color.white : Self.handleStroke, lineWidth: 1.5))
                .frame(width: 2 * Metrics.handleRadius, height: 2 * Metrics.handleRadius)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Point \(i + 1)")
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("zones.point.\(i)")
                .accessibilityAction(.default) { device.selectPoint(i) }
                .allowsHitTesting(false)
                .position(pts[i])
        }
        // The red × beside the selected point removes it; grey and inert at three points.
        if let s = editor.selectedPoint, pts.indices.contains(s) {
            let ok = pts.count > Zone.minPolygonPoints
            ZStack {
                Circle().fill(ok ? Self.red : Color(red: 0.35, green: 0.35, blue: 0.38))
                Circle().stroke(Color.white, lineWidth: 1.2)
                Text("×").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.white)
            }
            .frame(width: 2 * Metrics.removeRadius, height: 2 * Metrics.removeRadius)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ok ? "Remove the selected point" : "Remove the selected point (at least three points stay)")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("zones.pointRemove")
            .accessibilityAction(.default) { device.removeSelectedPoint() }
            .allowsHitTesting(false)
            .position(x: pts[s].x + Metrics.removeOffset.width, y: pts[s].y + Metrics.removeOffset.height)
        }
    }

    // MARK: Redraw outline

    @ViewBuilder
    private func redrawOverlay(_ points: [CGPoint]) -> some View {
        let fp = points.map { frame($0) }
        if fp.count >= 2 {
            Path { p in
                p.move(to: fp[0])
                for q in fp.dropFirst() { p.addLine(to: q) }
            }
            .stroke(Self.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        ForEach(fp.indices, id: \.self) { i in
            let first = i == 0
            Circle()
                .fill(first ? Self.yellow : Color.white)
                .overlay(Circle().stroke(Color.black, lineWidth: 1))
                .frame(width: first ? 12 : 8, height: first ? 12 : 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(first ? "First point of the outline: click it to close the outline" : "Outline point \(i + 1)")
                .accessibilityIdentifier(first ? "zones.redraw.first" : "zones.redraw.point.\(i)")
                .accessibilityAction(.default) { if first { device.closeRedraw() } }
                .allowsHitTesting(false)
                .position(fp[i])
        }
    }
}
