import SwiftUI

/// Themeprint's mark, the same as on the database's website: the bars of a sound in the shape of a fingerprint.
struct ThemeprintMark: View {
    private static let bars: [(x: CGFloat, from: CGFloat, to: CGFloat)] = [
        (15, 20.7, 31.4), (15, 40.6, 43.3), (23.5, 12.7, 20.4), (23.5, 29.6, 51.3), (32, 9.2, 12.4), (32, 21.6, 36.4), (32, 45.6, 54.8),
        (40.5, 12.7, 28.4), (40.5, 37.6, 51.3), (49, 20.7, 24.4), (49, 33.6, 43.3),
    ]

    /// Only the bars, in this color, for a button of its own.
    var bars: Color?

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 64
            if bars == nil { context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 15 * unit, style: .continuous), with: .color(.white)) }
            var path = Path()
            for bar in Self.bars {
                path.move(to: CGPoint(x: bar.x * unit, y: bar.from * unit))
                path.addLine(to: CGPoint(x: bar.x * unit, y: bar.to * unit))
            }
            context.stroke(path, with: .color(bars ?? .black), style: StrokeStyle(lineWidth: 5.4 * unit, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}
