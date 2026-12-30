// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The orb of the voice mode and of the big loading screens: dots in space that melt from one shape into the next.
// The same shapes as on the web (orb.js) and in the Windows app (orb.rs). Change them together.
import SwiftUI

enum OrbShape: Int, CaseIterable { case gather, listen, think, speak }

private struct Speck { var x = 0.0, y = 0.0, z = 0.0, light = 0.0 }

private extension OrbShape {
    /// Where a dot is, from -1 to 1 in three directions, and how bright it is. `loud` runs from 0 to 1.
    func speck(_ i: Int, of all: Int, _ t: Double, _ loud: Double) -> Speck {
        func part(_ x: Double) -> Double { x - x.rounded(.down) }
        func turn(_ a: inout Double, _ b: inout Double, _ angle: Double) {
            let c = cos(angle), s = sin(angle)
            (a, b) = (a * c - b * s, a * s + b * c)
        }
        let n = Double(i), share = (n + 0.5) / Double(all), one = part(n * 0.618034) - 0.5, two = part(n * 0.754878) - 0.5
        switch self {
        case .gather:  // a small galaxy
            let far = share.squareRoot(), a = far * 5.2 + Double(i % 3) * 2 * .pi / 3 + one * 0.9 - t * (2.1 - far)
            var p = Speck(x: cos(a) * far * 0.98, y: sin(a) * far * 0.98, z: two * 0.26 * (1 - far), light: 0.35 + 0.65 * (1 - far))
            turn(&p.y, &p.z, 1.02 + 0.16 * sin(t * 0.6))
            turn(&p.x, &p.y, -0.32)
            return p
        case .think:  // a ball of dots in which every belt turns at its own speed, with waves of light running through it
            let h = 1 - 2 * share, flat = (1 - h * h).squareRoot(), a = n * 2.399963 + t * 0.55 + 0.9 * sin(h * 2.4 + t * 0.7)
            let wave = sin(h * 5 - t * 2.1 + 1.6 * sin(a * 2 + t * 0.8)), far = 0.8 * (1 + 0.09 * wave + 0.05 * sin(a * 3 - t * 1.3) * flat)
            var p = Speck(x: cos(a) * flat * far, y: h * far, z: sin(a) * flat * far, light: 0.24 + 0.76 * pow(0.5 + 0.5 * wave, 3))
            turn(&p.x, &p.y, 0.38 + 0.2 * sin(t * 0.35))
            turn(&p.y, &p.z, 0.3 * sin(t * 0.27))
            return p
        case .listen, .speak:
            let h = 1 - 2 * share, flat = (1 - h * h).squareRoot(), a = n * 2.399963
            var p = Speck(x: cos(a) * flat, y: h, z: sin(a) * flat)
            let far: Double
            if self == .listen {  // a ball that swells where the sound goes through it
                turn(&p.x, &p.z, t * 0.35)
                let swell = sin(2.9 * p.x + 1.7 * t) * sin(2.6 * p.y - 1.3 * t) + 0.5 * sin(3.7 * p.z + 2.3 * t)
                far = 0.74 * (1 + 0.05 * swell + loud * 0.42 * max(0, swell + 0.3))
                p.light = 0.62 + 0.38 * min(1, max(0, swell)) * (0.35 + loud)
            } else {  // rings of sound run over it from the front
                turn(&p.x, &p.z, -t * 0.5)
                let wave = sin(7 * acos(max(-1, min(1, p.z * 0.94 + p.y * 0.34))) - 9 * t)
                far = 0.77 * (1 + (0.025 + 0.2 * loud) * wave)
                p.light = 0.5 + 0.5 * (0.5 + 0.5 * wave) * (0.4 + 0.6 * loud)
            }
            (p.x, p.y, p.z) = (p.x * far, p.y * far, p.z * far)
            return p
        }
    }
}

/// How far the shapes have melted. Asked while drawing, so it is a plain object that no view watches.
private final class OrbMotion {
    private var last: Double?, weights = [1.0, 0, 0, 0]
    private(set) var time = Double.random(in: 0...20), loud = 0.0

    func step(_ now: Double, _ shape: OrbShape?, _ want: Double, calm: Bool) -> [(OrbShape, Double)] {
        let step = min(0.05, max(0, now - (last ?? now)))
        last = now
        time += step * (calm ? 0.3 : 1)
        loud += (want - loud) * min(1, step * (want > loud ? 18 : 7))
        // without a shape it loads: it goes through them by itself
        let goal = shape ?? [.gather, .think, .listen][Int(time / 3.2) % 3]
        for one in OrbShape.allCases { weights[one.rawValue] += ((one == goal ? 1 : 0) - weights[one.rawValue]) * min(1, step * 4.5) }
        let shown = OrbShape.allCases.filter { weights[$0.rawValue] > 0.004 }, all = shown.reduce(0) { $0 + weights[$1.rawValue] }
        return shown.map { ($0, weights[$0.rawValue] / all) }
    }
}

struct Orb: View {
    var size: CGFloat = 130
    var color = Color.white
    var shape: OrbShape?                      // nothing: it is a loading sign
    var loud: () -> Double = { 0 }            // asked for every picture
    @State private var motion = OrbMotion()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation) { time in
            Canvas { canvas, area in
                let mix = motion.step(time.date.timeIntervalSinceReferenceDate, shape, loud(), calm: calm)
                draw(canvas, area, mix, motion.time, motion.loud)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Loading")
    }

    private func draw(_ canvas: GraphicsContext, _ area: CGSize, _ mix: [(OrbShape, Double)], _ t: Double, _ loud: Double) {
        let middle = CGPoint(x: area.width / 2, y: area.height / 2), scale = Double(area.width) * 0.36, count = size < 80 ? 150 : size < 160 ? 270 : 900
        let glow = Gradient(stops: (0...6).map { n in let far = Double(n) / 6; return .init(color: color.opacity((0.13 + 0.16 * loud) * (1 - far) * (1 - far)), location: far) })
        canvas.fill(Path(CGRect(origin: .zero, size: area)), with: .radialGradient(glow, center: middle, startRadius: 0, endRadius: area.width / 2))
        // dots of the same brightness are drawn at once
        var levels = [Path](repeating: Path(), count: 10)
        let thick = size < 80 ? 1.9 : size < 160 ? 1.35 : 0.8
        for i in 0..<count {
            var p = Speck()
            for (shape, share) in mix {
                let one = shape.speck(i, of: count, t, loud)
                p.x += one.x * share; p.y += one.y * share; p.z += one.z * share; p.light += one.light * share
            }
            let near = 2.6 / (2.6 - p.z), depth = min(1, max(0, 0.5 + p.z * 0.55)), r = scale * (0.0085 + 0.0125 * depth) * near * (0.8 + 0.4 * p.light) * thick
            levels[min(9, max(0, Int(p.light * (0.16 + 0.84 * depth) * 10)))].addEllipse(in: CGRect(x: middle.x + p.x * scale * near - r, y: middle.y - p.y * scale * near - r, width: r * 2, height: r * 2))
        }
        for (n, dots) in levels.enumerated() { canvas.fill(dots, with: .color(color.opacity(Double(n + 1) / 10))) }
    }
}
