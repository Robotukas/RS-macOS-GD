import AppKit
import SwiftUI

/// Draws the pictures of `RemapGlyph` in code (no image files): a small mouse with the pressed part filled, the pointer arrow, and the
/// media keys' SF Symbols. Template images take the colour of the text next to them; with a `color` the picture is drawn in that colour
/// (a menu row's grey detail, which sits inside an attributed string where a template would not be tinted).
enum RemapGlyphImage {
    /// The mouse picture of `spec`, `height` points tall.
    static func mouse(_ spec: MouseGlyphSpec, height: CGFloat, color: NSColor? = nil) -> NSImage {
        let k = height / CGFloat(MouseGlyphSpec.unitsHigh)
        let size = NSSize(width: CGFloat(spec.unitsWide) * k, height: height)
        let image = NSImage(size: size, flipped: true) { _ in
            (color ?? NSColor.black).set()
            draw(spec, scale: k)
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    private static func draw(_ spec: MouseGlyphSpec, scale k: CGFloat) {
        let ox = CGFloat(spec.bodyOffset)
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: (x + ox) * k, y: y * k) }
        func line(_ a: NSPoint, _ b: NSPoint, width: CGFloat) {
            let path = NSBezierPath()
            path.lineWidth = width * k
            path.move(to: a)
            path.line(to: b)
            path.stroke()
        }
        // The body: a rounded outline, a line across it under the two buttons, a short line between them.
        let bodyRect = NSRect(x: (1 + ox) * k, y: 1 * k, width: 10 * k, height: 14 * k)
        let body = NSBezierPath(roundedRect: bodyRect, xRadius: 4 * k, yRadius: 4 * k)
        body.lineWidth = 1.3 * k
        body.stroke()
        line(p(1, 7.4), p(11, 7.4), width: 1.1)
        line(p(6, 1), p(6, 2.5), width: 1.1)
        // The pressed button: its half of the body above the line, clipped to the outline.
        if spec.leftFilled || spec.rightFilled {
            NSGraphicsContext.saveGraphicsState()
            body.addClip()
            let half = NSRect(x: (spec.leftFilled ? 1 + ox : 6 + ox) * k, y: 1 * k, width: 5 * k, height: 6.4 * k)
            NSBezierPath(rect: half).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        // The wheel, between the buttons: filled for the middle button and the wheel steps.
        let wheel = NSBezierPath(roundedRect: NSRect(x: (4.8 + ox) * k, y: 2.6 * k, width: 2.4 * k, height: 3.8 * k),
                                 xRadius: 1.2 * k, yRadius: 1.2 * k)
        wheel.lineWidth = 1 * k
        if spec.wheelFilled { wheel.fill() }
        wheel.stroke()
        // An arrow beside the mouse for Wheel up and down.
        if let step = spec.wheelDirection {
            func q(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * k, y: y * k) }
            let up = step == .up
            let tip = up ? q(15, 3.5) : q(15, 12.5)
            line(up ? q(15, 12.5) : q(15, 3.5), tip, width: 1.4)
            line(up ? q(12.9, 5.8) : q(12.9, 10.2), tip, width: 1.4)
            line(tip, up ? q(17.1, 5.8) : q(17.1, 10.2), width: 1.4)
        }
        // A triangle on the side for Back (pointing left) and Forward (pointing right).
        if let side = spec.side {
            let tri = NSBezierPath()
            if side == .back {
                tri.move(to: NSPoint(x: 4.6 * k, y: 4.6 * k)); tri.line(to: NSPoint(x: 4.6 * k, y: 11.4 * k)); tri.line(to: NSPoint(x: 0.6 * k, y: 8 * k))
            } else {
                tri.move(to: NSPoint(x: 13.4 * k, y: 4.6 * k)); tri.line(to: NSPoint(x: 13.4 * k, y: 11.4 * k)); tri.line(to: NSPoint(x: 17.4 * k, y: 8 * k))
            }
            tri.close()
            tri.fill()
        }
    }

    /// The pointer arrow (the stick's mouse pointer), `height` points tall.
    static func pointer(height: CGFloat, color: NSColor? = nil) -> NSImage {
        let k = height / 14
        let image = NSImage(size: NSSize(width: 10 * k, height: height), flipped: true) { _ in
            (color ?? NSColor.black).set()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 1.2 * k, y: 1 * k))
            for (x, y) in [(1.2, 11.6), (4.0, 9.0), (6.0, 13.1), (7.7, 12.3), (5.7, 8.3), (9.3, 8.3)] {
                path.line(to: NSPoint(x: x * k, y: y * k))
            }
            path.close()
            path.fill()
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    /// An SF Symbol as a template image (nil if this macOS has no symbol of that name).
    static func symbol(_ name: String, pointSize: CGFloat, color: NSColor? = nil) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
        guard let color else { base.isTemplate = true; return base }
        let size = base.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }

    /// The picture of a glyph that has one (everything but a plain text glyph), `height` points tall.
    static func image(for glyph: RemapGlyph, height: CGFloat, color: NSColor? = nil) -> NSImage? {
        switch glyph {
        case .text: return nil
        case .symbol(let name): return symbol(name, pointSize: height * 0.9, color: color)
        case .mouse, .wheel: return mouse(MouseGlyphSpec(glyph: glyph), height: height, color: color)
        case .pointer: return pointer(height: height, color: color)
        }
    }
}

/// A glyph inside a label: text, or the picture, in the colour and size of the text around it.
struct RemapGlyphView: View {
    let glyph: RemapGlyph
    let fontSize: CGFloat

    var body: some View {
        switch glyph {
        case .text(let t):
            Text(t)
        case .symbol(let name):
            Image(systemName: name).font(.system(size: fontSize, weight: .medium))
        case .mouse, .wheel:
            picture
        case .pointer:
            HStack(spacing: fontSize * 0.2) {
                picture
                Text(glyph.trailingText ?? "")
            }
        }
    }

    private var picture: some View {
        let h = fontSize * 1.15
        let image = RemapGlyphImage.image(for: glyph, height: h)
        return Group {
            if let image {
                Image(nsImage: image).renderingMode(.template).interpolation(.high)
                    .frame(width: image.size.width, height: image.size.height)
            }
        }
    }
}
