// Bars that show how loud you are, newest last.
import SwiftUI

struct Wave: View {
    let levels: [Double]
    let color: Color
    var height: CGFloat = 24
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule().fill(color).frame(width: 2.5, height: max(3, height * level))
            }
        }
        .frame(height: height)
        .animation(.smooth(duration: 0.3), value: levels)
        .accessibilityHidden(true)
    }
}