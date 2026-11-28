import XCTest
@testable import GDHub

/// "Make even" under a view in Edit layout: both label spaces the same, never narrower than the labels need.
@MainActor
final class LabelSpaceTests: XCTestCase {
    typealias Gutters = ControlLayout.LabelGutters

    func testTheButtonShowsOnlyWhileTheTwoSidesDiffer() {
        XCTAssertTrue(LabelSpace.isUneven(Gutters(left: 0.24, right: 0.8455544473995263)))
        XCTAssertTrue(LabelSpace.isUneven(Gutters(left: 0.6, right: 0)))
        XCTAssertFalse(LabelSpace.isUneven(Gutters(left: 0.24, right: 0.24)))
        XCTAssertFalse(LabelSpace.isUneven(Gutters(left: 0.24, right: 0.243)), "a difference no slider can show")
    }

    func testWhatTheLabelsNeedIsTheFurthestReachPastThePicturePlusARoom() {
        XCTAssertEqual(LabelSpace.need(labelSpans: []), 0)
        XCTAssertEqual(LabelSpace.need(labelSpans: [(0.3, 0.4), (0.6, 0.9)]), 0, "every label on the picture")
        // The front of the owner's layout on 28 Nov: D-pad labels start 0.195 left of the picture, A / B / X / Y end 0.183
        // right of it.
        XCTAssertEqual(LabelSpace.need(labelSpans: [(-0.195, -0.05), (0.45, 0.55), (1.05, 1.183)]),
                       0.195 + LabelSpace.pad, accuracy: 1e-12)
        XCTAssertEqual(LabelSpace.need(labelSpans: [(0.9, 1.3)]), 0.3 + LabelSpace.pad, accuracy: 1e-12)
        XCTAssertEqual(LabelSpace.need(labelSpans: [(.nan, 2), (0.1, .infinity)]), 0, "a label not measured yet is left out")
    }

    func testEvenIsTheSmallerSideUnlessTheLabelsNeedMore() {
        // The owner's front after a right slider was bumped to 0.85: back to 0.24 on both sides.
        XCTAssertEqual(LabelSpace.even(Gutters(left: 0.24, right: 0.8455544473995263), need: 0.215), Gutters(left: 0.24, right: 0.24))
        // A side view with every label on one side: the empty side grows to what the labels need, the full side shrinks to it.
        XCTAssertEqual(LabelSpace.even(Gutters(left: 0.6, right: 0), need: 0.57), Gutters(left: 0.57, right: 0.57))
        // The labels need more than either side has.
        XCTAssertEqual(LabelSpace.even(Gutters(left: 0.1, right: 0.2), need: 0.5), Gutters(left: 0.5, right: 0.5))
        // Never past the sliders' range, never below zero, never from a value that is not a number.
        XCTAssertEqual(LabelSpace.even(Gutters(left: 0.1, right: 0.2), need: 3), Gutters(left: 1.2, right: 1.2))
        XCTAssertEqual(LabelSpace.even(Gutters(left: -0.4, right: 0.2), need: 0), Gutters(left: 0, right: 0))
        XCTAssertEqual(LabelSpace.even(Gutters(left: .nan, right: 0.2), need: .nan), Gutters(left: 0, right: 0))
    }

    func testMakeEvenChangesOnlyThatViewAndIsOneUndoStep() throws {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        l.setGutters(Gutters(left: 0.24, right: 0.8455544473995263), for: .front)
        let d = EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("label-space-\(UUID().uuidString).json")))
        d.beginEditingLayout()
        let before = try XCTUnwrap(d.layout)
        let steps = d.editor.undoStack.count

        d.evenLabelSpace(.front, need: 0.215)
        let after = try XCTUnwrap(d.layout)
        XCTAssertEqual(after.gutters(for: .front), Gutters(left: 0.24, right: 0.24))
        for side in [ControlLayout.Side.back, .sideLeft, .sideRight] {
            XCTAssertEqual(after.gutters(for: side), before.gutters(for: side), "\(side) untouched")
        }
        XCTAssertEqual(after.controls, before.controls)
        XCTAssertEqual(d.editor.undoStack.count, steps + 1)

        // Pressed again: already even, nothing changes and no step is added.
        d.evenLabelSpace(.front, need: 0.215)
        XCTAssertEqual(d.editor.undoStack.count, steps + 1)

        // Undo puts the uneven space back.
        d.undoEdit()
        XCTAssertEqual(d.layout?.gutters(for: .front), Gutters(left: 0.24, right: 0.8455544473995263))
        d.cancelEditingLayout()
    }

    func testTheRequestNamesTheView() {
        let e = LayoutEditor()
        XCTAssertNil(e.evenSpaceRequest)
        e.requestEvenSpace(.front)
        let first = e.evenSpaceRequest
        XCTAssertEqual(first?.side, .front)
        e.requestEvenSpace(.front)
        XCTAssertNotEqual(e.evenSpaceRequest, first, "a second press is a new request, so the view acts on it again")
    }
}
