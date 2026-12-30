import SwiftUI

/// hop's mark: the prompt sign as five dots in formation. The dot in front
/// takes the foreground colour; the four behind it are agents. The same
/// drawing as the web's HopMark and the app icon (hop2/macos/Resources/
/// icon.svg), with the small-size proportions the web uses.
struct HopMark: View {
    /// Height in points; the width follows the drawing (77 × 90).
    var size: CGFloat = 16

    /// In the drawing's own units (viewBox 14 5 77 90). The first is the
    /// one in front.
    static let dots: [(x: CGFloat, y: CGFloat, r: CGFloat, color: Color?)] = [
        (74, 50, 13, nil),
        (50.5, 29.5, 11, Color(red: 0xa9 / 255, green: 0x8b / 255, blue: 0xff / 255)),
        (50.5, 70.5, 11, Color(red: 0x2f / 255, green: 0xc4 / 255, blue: 0xb2 / 255)),
        (27, 16, 9, Color(red: 0xff / 255, green: 0xb5 / 255, blue: 0x47 / 255)),
        (27, 84, 9, Color(red: 0x5b / 255, green: 0x9b / 255, blue: 0xff / 255)),
    ]
    static let box = CGRect(x: 14, y: 5, width: 77, height: 90)

    var body: some View {
        Canvas { ctx, canvas in
            let k = canvas.height / Self.box.height
            for d in Self.dots {
                let r = d.r * k
                let c = CGPoint(x: (d.x - Self.box.minX) * k, y: (d.y - Self.box.minY) * k)
                let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                if let colour = d.color { ctx.fill(dot, with: .color(colour)) } else { ctx.fill(dot, with: .foreground) }
            }
        }
        .frame(width: size * Self.box.width / Self.box.height, height: size)
        .accessibilityHidden(true)
    }
}
