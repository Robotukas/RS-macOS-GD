import XCTest
@testable import GDHub

/// Lights, phase L4: the editor around the zone machinery (which LightsModelTests drives at the device API): the list's
/// lights group, the edit layer's pure helpers, the edit bar's hint, the Follow menu's leaders, and the hit priority of a
/// handle that sits inside its own reach of the zone's centre (a thin pill's thickness handle, found with the first light).
/// The devices write their layout into the unit tests' throw-away folder; the tests skip themselves when that is not in use.
@MainActor
final class LightsEditorTests: XCTestCase {
    typealias Control = ControlLayout.Control
    typealias Model = ZoneEditModel

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.folderIsThrowAway, "the layout folder is not the unit tests' throw-away folder")
        Self.wipeLayoutFiles()
    }

    override func tearDown() { if Self.folderIsThrowAway { Self.wipeLayoutFiles() } }

    private static var folderIsThrowAway: Bool {
        ControlLayout.userLayoutURL.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path)
    }

    private static func wipeLayoutFiles() {
        let fm = FileManager.default
        for u in [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory] {
            try? fm.removeItem(at: u)
        }
    }

    // MARK: Helpers

    private let W = 670.0, H = 480.0
    private var natural: ViewGeometry { ViewGeometry(originX: 0, imgW: 670, imgH: 480) }
    private let turnGap = Double(ZoneEditModel.Metrics.turnGap)

    private func button(_ id: String, x: Double = 0.5, y: Double = 0.5, zone: Zone? = nil, order: Int = 1) -> Control {
        var c = Control(id: id, label: id.uppercased(), kind: .button, order: order, view: .front, x: x, y: y)
        c.zone = zone
        return c
    }

    private func layout(_ controls: [Control] = []) throws -> ControlLayout {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        l.controls = controls
        return l
    }

    private func zonesDevice(_ controls: [Control] = []) throws -> EnvisionProDevice {
        let d = EnvisionProDevice(layout: try layout(controls), store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("lights-editor-\(UUID().uuidString).json")))
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        return d
    }

    @discardableResult
    private func drop(_ d: EnvisionProDevice, _ id: String, at p: CGPoint, side: ControlLayout.Side = .front) -> Bool {
        d.dropZone(payload: ZoneListModel.payload(for: id), side: side, at: p, view: natural)
    }

    private func hit(_ d: EnvisionProDevice, _ p: CGPoint, selected id: String?) throws -> Model.Hit {
        let l = try XCTUnwrap(d.layout)
        let sel = id.flatMap { id in l.zoneItem(id: id).map { (id, l.geometry(of: $0)) } }
        return Model.hit(at: p, view: natural, info: l.images.info(for: .front), side: .front, layout: l, cache: d.zoneGeometry,
                         selected: sel, selectedPoint: nil)
    }

    private func handle(_ d: EnvisionProDevice, _ id: String, _ h: Model.Handle) throws -> CGPoint {
        let g = try XCTUnwrap(d.zoneGeometry[id])
        return try XCTUnwrap(Model.handlePositions(of: g, turnGap: turnGap)[h])
    }

    private func zone(_ d: EnvisionProDevice, _ id: String) throws -> Zone {
        let l = try XCTUnwrap(d.layout)
        return l.zone(for: try XCTUnwrap(l.zoneItem(id: id)))
    }

    // MARK: The list

    func testTheLightsGroupHasItsOwnTitleAndCountsOnlyInZones() {
        XCTAssertEqual(ZoneListModel.lightsTitle(count: 6), "Lights to place (6) \u{2014} drag one onto the picture where the light is:")
        XCTAssertEqual(ZoneListModel.lightsTitle(count: 1), "Lights to place (1) \u{2014} drag one onto the picture where the light is:")
        // Zones: buttons and lights; Mapping: buttons only.
        XCTAssertEqual(ZoneListModel.stripCount(buttons: 2, lights: 6, editingZones: true), 8)
        XCTAssertEqual(ZoneListModel.stripCount(buttons: 2, lights: 6, editingZones: false), 2)
        XCTAssertTrue(ZoneListModel.stripShown(unplacedCount: ZoneListModel.stripCount(buttons: 0, lights: 6, editingZones: true),
                                               editingZones: true, remapping: false), "lights alone show the strip in Zones")
        XCTAssertFalse(ZoneListModel.stripShown(unplacedCount: ZoneListModel.stripCount(buttons: 0, lights: 6, editingZones: false),
                                                editingZones: false, remapping: true), "Mapping never shows a light")
    }

    func testTheStripListsLightsInTheDescriptionsOrderAndButtonsAndLightsApart() throws {
        var unplaced = button("u", order: 2); unplaced.placed = false
        let d = try zonesDevice([button("a"), unplaced])
        XCTAssertEqual(d.unplacedControls.map(\.id), ["u"])
        XCTAssertEqual(d.unplacedLights.map(\.id), ["light.profile", "light.bar", "light.g2", "light.g4", "light.battery", "light.mute"])
        // Placing one takes it out of the lights group (the count in the title follows).
        drop(d, "light.bar", at: CGPoint(x: 300, y: 200))
        XCTAssertEqual(d.unplacedLights.count, 5)
        XCTAssertFalse(d.unplacedLights.contains { $0.id == "light.bar" })
        XCTAssertEqual(d.unplacedControls.map(\.id), ["u"])
    }

    func testAChipOfALightIsAcceptedByTheDropAndCarriesTheZonePayload() throws {
        let d = try zonesDevice()
        XCTAssertEqual(ZoneListModel.payload(for: "light.g2"), "gdhub.zone:light.g2")
        XCTAssertEqual(ZoneListModel.controlID(fromPayload: "gdhub.zone:light.g2"), "light.g2")
        XCTAssertFalse(d.canAcceptZoneDrop)
        d.editor.draggingZoneID = "light.g2"
        XCTAssertTrue(d.canAcceptZoneDrop)
        XCTAssertTrue(drop(d, "light.g2", at: CGPoint(x: 100, y: 100)))
        XCTAssertFalse(d.canAcceptZoneDrop, "placed now; the drag is over")
        let light = try XCTUnwrap(d.layout?.zoneItem(id: "light.g2"))
        XCTAssertEqual(ZoneListModel.dragHelp(for: light), "Drag G2 light onto the picture where that light is on your controller")
        XCTAssertEqual(ZoneListModel.dragHelp(for: button("a")), "Drag A onto the view where the button is")
    }

    // MARK: The edit layer

    func testEditLightsAreThePlacedLightsOfOneSideInDrawOrder() throws {
        let d = try zonesDevice([button("a", zone: .circle(cx: 0.5, cy: 0.5, r: 0.05))])
        drop(d, "light.profile", at: CGPoint(x: 300, y: 200))
        drop(d, "light.bar", at: CGPoint(x: 300, y: 300))
        drop(d, "light.g2", at: CGPoint(x: 100, y: 100), side: .back)
        let l = try XCTUnwrap(d.layout)
        let front = ZoneDrawing.editLights(layout: l, side: .front, cache: d.zoneGeometry).map(\.id)
        XCTAssertEqual(Set(front), ["light.profile", "light.bar"])
        XCTAssertEqual(ZoneDrawing.editLights(layout: l, side: .back, cache: d.zoneGeometry).map(\.id), ["light.g2"])
        XCTAssertTrue(ZoneDrawing.editLights(layout: l, side: .sideLeft, cache: d.zoneGeometry).isEmpty)
        // The unplaced ones are not drawn, and the button is not a light.
        XCTAssertFalse(front.contains("light.mute"))
        XCTAssertFalse(front.contains("a"))
    }

    func testALightIsFilledWithItsColourAtHalfStrengthOrDarkAtAQuarterWhenUnlit() {
        let green = LightPaint(color: LightRGB(r: 0.2, g: 0.78, b: 0.35), state: "green", blink: .none)
        let lit = ZoneDrawing.lightEditFill(green)
        XCTAssertEqual(lit.color, green.color)
        XCTAssertEqual(lit.opacity, 0.5)
        let blinking = ZoneDrawing.lightEditFill(LightPaint(color: green.color, state: "critical", blink: .fast))
        XCTAssertEqual(blinking.opacity, 0.5, "the editor never blinks")
        let unlit = ZoneDrawing.lightEditFill(nil)
        XCTAssertNil(unlit.color)
        XCTAssertEqual(unlit.opacity, 0.25)
    }

    func testOnlyTheSelectedLightsShowTheirNameAndAboveTheirTurnHandle() throws {
        let d = try zonesDevice()
        drop(d, "light.profile", at: CGPoint(x: 300, y: 240))
        drop(d, "light.bar", at: CGPoint(x: 300, y: 300))
        let lights = ZoneDrawing.editLights(layout: try XCTUnwrap(d.layout), side: .front, cache: d.zoneGeometry)
        XCTAssertTrue(ZoneDrawing.lightsNamed(lights, selected: []).isEmpty)
        XCTAssertEqual(ZoneDrawing.lightsNamed(lights, selected: ["light.bar"]).map(\.id), ["light.bar"])
        XCTAssertEqual(Set(ZoneDrawing.lightsNamed(lights, selected: ["light.bar", "light.profile", "gone"]).map(\.id)),
                       ["light.bar", "light.profile"])
        // The name sits above the zone, and higher still when a turn handle floats there; it stays inside the view.
        let f = CGRect(x: 280, y: 236, width: 40, height: 8)
        let size = CGSize(width: 800, height: 600)
        let plain = ZoneDrawing.lightNameCentre(zoneFrame: f, hasTurnHandle: false, frameSize: size)
        let withHandle = ZoneDrawing.lightNameCentre(zoneFrame: f, hasTurnHandle: true, frameSize: size)
        XCTAssertLessThan(plain.y, f.minY)
        XCTAssertLessThan(withHandle.y, plain.y - 20)
        XCTAssertEqual(plain.x, f.midX)
        let atTop = ZoneDrawing.lightNameCentre(zoneFrame: CGRect(x: 10, y: 2, width: 40, height: 8), hasTurnHandle: true, frameSize: size)
        XCTAssertGreaterThanOrEqual(atTop.y, 7)
    }

    func testOtherLightsShowTheirNameOnHoverAndNothingElseDoes() throws {
        let d = try zonesDevice([button("a", zone: .circle(cx: 0.2, cy: 0.2, r: 0.04))])
        drop(d, "light.g4", at: CGPoint(x: 300, y: 240))
        let l = try XCTUnwrap(d.layout)
        let info = l.images.info(for: .front)
        func name(_ p: CGPoint, selected: Set<String> = []) -> String? {
            Model.lightHoverName(at: p, view: natural, info: info, side: .front, layout: l, cache: d.zoneGeometry, selected: selected)
        }
        XCTAssertEqual(name(CGPoint(x: 300, y: 240)), "G4 light")
        XCTAssertNil(name(CGPoint(x: 300, y: 240), selected: ["light.g4"]), "the selected light has its name drawn already")
        XCTAssertNil(name(CGPoint(x: 134, y: 96)), "a button is not a light")
        XCTAssertNil(name(CGPoint(x: 600, y: 440)))
    }

    func testPlacedLightsAreAccessibilityElementsNamedLightWithTheirOwnId() throws {
        let d = try zonesDevice([button("a")])
        let l = try XCTUnwrap(d.layout)
        let light = try XCTUnwrap(l.zoneItem(id: "light.profile"))
        XCTAssertEqual(ZoneDrawing.zoneAccessibility(light).label, "Profile light (G3), light")
        XCTAssertEqual(ZoneDrawing.zoneAccessibility(light).id, "zones.light.light.profile")
        XCTAssertEqual(ZoneDrawing.zoneAccessibility(button("a")).label, "A zone")
        XCTAssertEqual(ZoneDrawing.zoneAccessibility(button("a")).id, "zones.zone.a")
    }

    func testALightIsNeverTooCloseOnAnyPathTheEditLayerReads() throws {
        let d = try zonesDevice([button("a", x: 0.5, y: 0.5, zone: .circle(cx: 0.5, cy: 0.5, r: 0.05))])
        drop(d, "light.profile", at: CGPoint(x: 0.5 * W + 20, y: 0.5 * H))
        drop(d, "light.bar", at: CGPoint(x: 0.5 * W + 25, y: 0.5 * H))
        XCTAssertTrue(d.zoneTooClose.isEmpty)
    }

    // MARK: The edit bar

    func testTheHintDoesNotReadAsUnfinishedBecauseLightsWait() throws {
        // Buttons waiting is work to finish; lights waiting is optional.
        XCTAssertTrue(ZoneEditBar.hintWithNothingSelected(buttonsWaiting: 1, lightsWaiting: 6).contains("drag one from the list"))
        let lightsOnly = ZoneEditBar.hintWithNothingSelected(buttonsWaiting: 0, lightsWaiting: 6)
        XCTAssertTrue(lightsOnly.hasPrefix("Zones: click a zone to change it"))
        XCTAssertTrue(lightsOnly.contains("when you want it shown"))
        XCTAssertFalse(lightsOnly.contains("drag one from the list"))
        XCTAssertEqual(ZoneEditBar.hintWithNothingSelected(buttonsWaiting: 0, lightsWaiting: 0),
                       "Zones: click a zone to change it; Shift-click or drag a box to pick several.")
        // Through the device: the six lights of the bundled description wait and no button does.
        let d = try zonesDevice([button("a")])
        XCTAssertEqual(ZoneEditBar.hint(edit: d.layoutEdit, editor: d.editor), lightsOnly)
    }

    func testASelectedLightGetsTheShapeToolsAndItsOwnHint() throws {
        let d = try zonesDevice([button("a")])
        drop(d, "light.profile", at: CGPoint(x: 300, y: 240))
        XCTAssertEqual(d.selectedZoneControl?.isLight, true)
        XCTAssertEqual(d.selectedZoneGeometry?.zone.shape, .pill)
        XCTAssertTrue(ZoneEditBar.hint(edit: d.layoutEdit, editor: d.editor).contains("white handles for length and thickness"))
        XCTAssertTrue(ZoneListModel.canReset(try XCTUnwrap(d.selectedZoneControl)) == false, "still the default pill")
        d.setZoneShape(.rect)
        XCTAssertEqual(d.selectedZoneGeometry?.zone.shape, .rect)
        XCTAssertTrue(ZoneListModel.canReset(try XCTUnwrap(d.selectedZoneControl)))
    }

    // MARK: The Follow menu

    func testALightIsOfferedLightsAndButtonsAsLeadersAndAButtonNeverALight() throws {
        let d = try zonesDevice([button("a", x: 0.3, y: 0.3, zone: .circle(cx: 0.3, cy: 0.3, r: 0.03)),
                                 button("b", x: 0.6, y: 0.3, zone: .circle(cx: 0.6, cy: 0.3, r: 0.03), order: 2)])
        drop(d, "light.profile", at: CGPoint(x: 0.2 * W, y: 0.7 * H))
        drop(d, "light.bar", at: CGPoint(x: 0.5 * W, y: 0.7 * H))
        drop(d, "light.g2", at: CGPoint(x: 0.7 * W, y: 0.7 * H))
        // The unplaced lights (G4, battery, mute) are offered to nobody.
        XCTAssertEqual(Set(d.followLeaderChoices(for: "light.bar").map(\.id)), ["a", "b", "light.profile", "light.g2"])
        XCTAssertEqual(d.followLeaderChoices(for: "a").map(\.id), ["b"])
        XCTAssertEqual(d.followLeaderChoices(for: "b").map(\.id), ["a"])
        // The menu shows the light's own label.
        XCTAssertTrue(d.followLeaderChoices(for: "light.bar").contains { $0.label == "Profile light (G3)" })
        // A light that follows a light still lists the others, minus its own followers.
        XCTAssertTrue(d.follow("light.g2", leader: "light.bar"))
        XCTAssertEqual(Set(d.followLeaderChoices(for: "light.bar").map(\.id)), ["a", "b", "light.profile"], "its follower is not offered")
        XCTAssertEqual(Set(d.followLeaderChoices(for: "light.g2").map(\.id)), ["a", "b", "light.profile", "light.bar"])
    }

    // MARK: A handle inside its own reach of the centre

    func testPressingTheCentreOfASelectedThinLightMovesItAndAnEndHandleStillResizes() throws {
        let d = try zonesDevice()
        drop(d, "light.profile", at: CGPoint(x: 335, y: 240))
        let g = try XCTUnwrap(d.zoneGeometry["light.profile"])
        let c = g.centre
        // 0.06 x 0.012 of 670 px: 40 long, 8 thick; the thickness handle is 4 px from the centre, inside the 9 pt reach.
        XCTAssertEqual(g.zone.h * W / 2, 4.02, accuracy: 1e-9)
        let thickness = try handle(d, "light.profile", .thickness)
        XCTAssertLessThan(hypot(thickness.x - c.x, thickness.y - c.y), ZoneEditModel.Metrics.handleHit)

        // The centre and a point a little off it, inside the body, are the zone's.
        XCTAssertEqual(try hit(d, c, selected: "light.profile"), .zone("light.profile"))
        XCTAssertEqual(try hit(d, CGPoint(x: c.x + 8, y: c.y - 2), selected: "light.profile"), .zone("light.profile"))
        XCTAssertEqual(try hit(d, CGPoint(x: c.x - 15, y: c.y + 1), selected: "light.profile"), .zone("light.profile"))
        // The handle itself, and a press just outside the body on the handle's side, still resize its thickness.
        XCTAssertEqual(try hit(d, thickness, selected: "light.profile"), .handle(.thickness))
        XCTAssertEqual(try hit(d, CGPoint(x: thickness.x, y: thickness.y + 3), selected: "light.profile"), .handle(.thickness))
        // The end handle and the turn handle are far from the centre: unchanged.
        let length = try handle(d, "light.profile", .length)
        XCTAssertEqual(try hit(d, length, selected: "light.profile"), .handle(.length))
        XCTAssertEqual(try hit(d, CGPoint(x: length.x + 6, y: length.y), selected: "light.profile"), .handle(.length))
        XCTAssertEqual(try hit(d, try handle(d, "light.profile", .turn), selected: "light.profile"), .handle(.turn))

        // Through the device: a press at the centre drags the whole light, size untouched.
        d.editor.closeUndoBurst()
        let steps = d.editor.undoStack.count
        d.zonePress(at: c, side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: c.x + 50, y: c.y + 30), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: c.x + 50, y: c.y + 30), side: .front, view: natural)
        XCTAssertEqual(d.editor.undoStack.count, steps + 1)
        var z = try zone(d, "light.profile")
        XCTAssertEqual(z.cx, 0.5 + 50 / W, accuracy: 1e-9)
        XCTAssertEqual(z.cy, 0.5 + 30 / H, accuracy: 1e-9)
        XCTAssertEqual(z.w, 0.06, accuracy: 1e-9); XCTAssertEqual(z.h, 0.012, accuracy: 1e-9)

        // A press on the end handle resizes its length, as before.
        let end = try handle(d, "light.profile", .length)
        d.zonePress(at: end, side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: end.x + 20, y: end.y), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: end.x + 20, y: end.y), side: .front, view: natural)
        z = try zone(d, "light.profile")
        XCTAssertEqual(z.w, 0.06 + 40 / W, accuracy: 1e-9)
        // And the thickness handle makes it thicker.
        let thick = try handle(d, "light.profile", .thickness)
        d.zonePress(at: thick, side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: thick.x, y: thick.y + 10), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: thick.x, y: thick.y + 10), side: .front, view: natural)
        XCTAssertGreaterThan(try zone(d, "light.profile").h, 0.012)
    }

    func testTheSameHoldsForAThinButtonZoneAndATinyCircleAndNotForAnOrdinaryZone() throws {
        let d = try zonesDevice([button("thin", x: 0.5, y: 0.25, zone: .pill(cx: 0.5, cy: 0.25, w: 0.1, h: 0.012)),
                                 button("tiny", x: 0.2, y: 0.7, zone: .circle(cx: 0.2, cy: 0.7, r: 0.004), order: 2),
                                 button("big", x: 0.7, y: 0.7, zone: .circle(cx: 0.7, cy: 0.7, r: 0.05), order: 3)])
        // Thin button zone: the centre moves it, the thickness handle resizes it.
        let thin = try XCTUnwrap(d.zoneGeometry["thin"]).centre
        XCTAssertEqual(try hit(d, thin, selected: "thin"), .zone("thin"))
        XCTAssertEqual(try hit(d, try handle(d, "thin", .thickness), selected: "thin"), .handle(.thickness))
        // Tiny circle (about 2.7 px): the centre moves it, its edge handle resizes it.
        let tiny = try XCTUnwrap(d.zoneGeometry["tiny"]).centre
        XCTAssertEqual(try hit(d, tiny, selected: "tiny"), .zone("tiny"))
        XCTAssertEqual(try hit(d, try handle(d, "tiny", .radius), selected: "tiny"), .handle(.radius))
        XCTAssertEqual(try hit(d, CGPoint(x: tiny.x + 6, y: tiny.y), selected: "tiny"), .handle(.radius), "outside the body: the handle")
        // An ordinary zone is as before: a press near its handle, even inside the body, takes the handle.
        let big = try XCTUnwrap(d.zoneGeometry["big"])
        let edge = try handle(d, "big", .radius)
        XCTAssertEqual(try hit(d, CGPoint(x: edge.x - 5, y: edge.y), selected: "big"), .handle(.radius))
        XCTAssertEqual(try hit(d, big.centre, selected: "big"), .zone("big"))
    }
}
