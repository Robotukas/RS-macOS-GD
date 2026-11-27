import SwiftUI

/// A zone drawn inside its box frame: circle, pill, rectangle or polygon.
///
/// The frame it is given is the zone's axis-aligned box in image pixels times the view's image scale (what
/// `ZoneDrawing.hotspotFrame` returns), so the same shape serves fill, stroke, `clipShape` (trigger fill),
/// `contentShape` (click area) and the learning / Developer pulses. Built from the zone geometry the device caches, never
/// worked out per frame beyond the path itself.
///
/// - circle: `Path(ellipseIn:)` in the frame (a legacy circle is exactly what `Circle()` drew).
/// - pill of an un-zoned control: `Capsule()` in the frame (exactly today's capsule in its 2d by d frame).
/// - pill of a zone: a circular-ended capsule of the zone's length and thickness (the ends the outline, hit tests and
///   overlap use), turned about the frame's centre.
/// - rectangle: a rounded rectangle (corner = `ZoneGeometry.rectCorner` of the thickness), turned about the centre.
/// - polygon: the pixel outline, mapped from the box into the frame.
///
/// A frame a little larger than the box (the selection outline of an un-zoned control uses `padding(-2)`) grows the
/// shape with it.
struct ZoneShape: Shape {
    let geometry: ZoneGeometry

    func path(in rect: CGRect) -> Path {
        let g = geometry, b = g.box, z = g.zone
        guard b.width > 0, b.height > 0, rect.width > 0, rect.height > 0 else { return Path() }
        let sx = rect.width / b.width, sy = rect.height / b.height
        let imageW = Double(g.imageSize.width)
        switch z.shape {
        case .circle:
            return Path(ellipseIn: rect)
        case .pill:
            if g.isLegacy { return Capsule().path(in: rect) }
            let local = CGRect(x: -z.w * imageW * sx / 2, y: -z.h * imageW * sx / 2, width: z.w * imageW * sx, height: z.h * imageW * sx)
            return Self.turned(Capsule(style: .circular).path(in: local), by: z.rot, about: CGPoint(x: rect.midX, y: rect.midY))
        case .rect:
            let w = z.w * imageW * sx, h = z.h * imageW * sx
            let corner = min(w, h) * ZoneGeometry.rectCorner
            let local = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            return Self.turned(RoundedRectangle(cornerRadius: corner, style: .circular).path(in: local), by: z.rot,
                               about: CGPoint(x: rect.midX, y: rect.midY))
        case .polygon:
            var p = Path()
            for (i, pt) in g.outline.enumerated() {
                let q = CGPoint(x: rect.minX + (pt.x - b.minX) * sx, y: rect.minY + (pt.y - b.minY) * sy)
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
            p.closeSubpath()
            return p
        }
    }

    /// `path` (centred on the origin) turned clockwise on screen by `angle` radians and moved to `centre`.
    private static func turned(_ path: Path, by angle: Double, about centre: CGPoint) -> Path {
        path.applying(CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: centre.x, y: centre.y)))
    }
}
