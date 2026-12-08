import SwiftUI

/// How a zone is lit for a press, as the Envision's page draws it (`HotspotView`, moved here unchanged so that the page of a listed controller lights
/// with the same code): a pressed button or stick filled orange, a **linked** control (the pad is sending the item this drawing stands for) a dimmer
/// orange fill with an outline, a trigger filled from the bottom by how far it is pressed, and a stick's dot where the stick is.
/// What lights is `RemapLighting`'s; this draws it.
struct ZoneLightMark: View {
    let shape: ZoneShape
    let kind: ControlLayout.Kind
    let level: RemapLighting.Level?
    /// 0...1 for a trigger the frame says a value of; nil otherwise.
    let trigger: Double?
    /// -1...1, x to the right, y downward, for a stick the frame says a position of; nil otherwise.
    let stick: CGPoint?
    /// The zone's box height in points (a trigger's fill).
    let height: CGFloat
    /// The smaller box side (what sizes a stick's dot).
    let diameter: CGFloat
    /// A polygon's centre is not the middle of its box; the stick's dot follows the centre.
    let centreOffset: CGSize

    private var active: Bool { level == .pressed }

    var body: some View {
        ZStack {
            if level == .linked {
                shape.fill(Color.orange.opacity(0.2))
                shape.stroke(Color.orange.opacity(0.55), lineWidth: 1)
            }
            if kind == .trigger, let t = trigger {
                if t > 0.02 {
                    ZStack(alignment: .bottom) {
                        Color.clear
                        Rectangle().fill(Color.orange.opacity(0.7)).frame(height: height * t)
                    }
                    .clipShape(shape)
                    shape.stroke(Color.orange.opacity(0.8), lineWidth: 1)
                }
            } else if active {
                shape.fill(Color.orange.opacity(kind == .stick ? 0.3 : 0.6))
                shape.stroke(Color.orange, lineWidth: 1.5)
            }

            if kind == .stick, let p = stick {
                let travel = diameter / 2 * 0.65
                Circle()
                    .fill(Color.orange)
                    .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
                    .frame(width: diameter * 0.22, height: diameter * 0.22)
                    .offset(x: p.x * travel + centreOffset.width, y: p.y * travel + centreOffset.height)
            }
        }
    }
}
