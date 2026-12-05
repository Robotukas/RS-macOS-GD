import SwiftUI

/// How a zone is marked for a Developer step: the purple pulse of the control a step asks for, the ring of a finished step in its
/// verdict colour, the slash of a skipped one. Moved here unchanged from the Envision page's `HotspotView`, so that the page of a
/// listed device marks its zones with the same code.
///
/// `width` and `height` are the zone's frame in points, `diameter` the smaller of the two, and `centreOffset` how far a polygon's
/// centre is from the middle of its box (zero for every other shape).
struct DevHighlightOutline: View {
    let highlight: DevHighlight?
    let paused: Bool
    let shape: ZoneShape
    let width: CGFloat
    let height: CGFloat
    let diameter: CGFloat
    let centreOffset: CGSize

    var body: some View {
        let purple = DevPalette.purple
        switch highlight {
        case .wanted?:
            if paused {
                shape.fill(purple.opacity(0.2))
                shape.stroke(purple, lineWidth: 3)
                Text("❚❚").font(.system(size: max(diameter * 0.35, 9), weight: .heavy)).foregroundStyle(purple)
                    .offset(centreOffset)
            } else {
                DevPulse(shape: shape)
            }
        case .linked?:
            shape.stroke(purple.opacity(0.55), lineWidth: 2)
        case .passed?:
            shape.stroke(DevPalette.pass, lineWidth: 2.5)
        case .failed?:
            shape.stroke(DevPalette.fail, lineWidth: 2.5)
        case .inconclusive?:
            shape.stroke(DevPalette.inconclusive, lineWidth: 2.5)
        case .recorded?:
            shape.stroke(DevPalette.recorded, lineWidth: 2.5)
        case .skipped?:
            shape.stroke(DevPalette.skipped, lineWidth: 2)
            Path { p in
                p.move(to: CGPoint(x: width * 0.15, y: height * 0.85))
                p.addLine(to: CGPoint(x: width * 0.85, y: height * 0.15))
            }
            .stroke(DevPalette.skipped, lineWidth: 1.5)
            .frame(width: width, height: height)
        case .restOutline?:
            shape.stroke(purple.opacity(0.25), lineWidth: 1)
        case nil:
            EmptyView()
        }
    }
}

/// The purple pulse of the control a step asks for.
struct DevPulse: View {
    let shape: ZoneShape

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let phase = 0.5 + 0.5 * sin(t * 2 * .pi / 1.1)
            ZStack {
                shape.fill(DevPalette.purple.opacity(0.25))
                shape.stroke(DevPalette.purple, lineWidth: 3)
            }
            .scaleEffect(1 + 0.12 * phase)
            .shadow(color: DevPalette.purple.opacity(0.4 + 0.3 * phase), radius: 8)
        }
    }
}

/// How the input monitor marks a zone: the control a signal belongs to is filled orange (as the Envision's page draws a pressed button), a
/// control that sends the very same signal has a dashed orange outline. It sits beside `DevHighlightOutline`; a Developer step's purple is
/// drawn by that one and is not changed.
struct DevLitOutline: View {
    let lit: DevLit?
    let shape: ZoneShape

    var body: some View {
        switch lit {
        case .pressed?:
            shape.fill(Color.orange.opacity(0.55))
            shape.stroke(Color.orange, lineWidth: 2.5)
        case .same?:
            shape.stroke(Color.orange, style: StrokeStyle(lineWidth: 2.5, dash: [4, 3]))
        case nil:
            EmptyView()
        }
    }
}
