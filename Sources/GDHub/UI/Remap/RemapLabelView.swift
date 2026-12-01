import SwiftUI

/// The inside of a label pill: the control's name, then (once remapped) the arrow and what it sends, on one line, in orange (grey for
/// Nothing). A key, mouse, media or stick pick is a symbol or a small picture (`RemapGlyphView`); a remapped G key shows only that.
struct RemapLabelContent: View {
    let label: RemapLabel
    /// The Developer-mode mark that follows the name.
    let mark: String
    let color: Color
    let fontSize: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            if !label.symbolOnly { Text(label.text).foregroundColor(color) }
            if let s = label.suffix {
                let tint = s.style == .nothing ? RemapColors.off : RemapColors.accent
                if let glyph = s.glyph {
                    if !label.symbolOnly { Text(" " + s.text + " ").foregroundColor(tint) }
                    RemapGlyphView(glyph: glyph, fontSize: fontSize).foregroundColor(tint)
                } else {
                    Text(" " + s.text).foregroundColor(tint)
                }
            }
            if !mark.isEmpty { Text(mark).foregroundColor(color) }
        }
    }
}
