// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// The dances of the thinking mark, for the app and for its Live Activity.
import SwiftUI

// The same eight dances as in the Windows app (mark.rs). Change both together, so that Onyx moves the same everywhere.

/// One of the eight pieces: a dot, or a facet when it has a length. Places run from -1 to 1.
struct Piece {
    var x = 0.0, y = 0.0    // the middle
    var hx = 0.0, hy = 0.0  // from the middle to one end
    var wide = 0.36, light = 0.85

    static func dot(_ x: Double, _ y: Double, _ wide: Double, _ light: Double) -> Piece { Piece(x: x, y: y, wide: wide, light: light) }

    static func facet(_ angle: Double, away: Double, light: Double) -> Piece {
        Piece(x: away * cos(angle), y: away * sin(angle), hx: -0.27 * sin(angle), hy: 0.27 * cos(angle), wide: 0.24, light: light)
    }

    /// How bright a facet is while the light runs around the ring.
    static func trail(_ turns: Double, _ n: Int) -> Double {
        let place = (turns * 8 - Double(n)) / 8, behind = place - place.rounded(.down)
        return 0.14 + 0.86 * (1 - behind) * (1 - behind)
    }

    func mixed(with other: Piece, _ share: Double) -> Piece {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * share }
        return Piece(x: mix(x, other.x), y: mix(y, other.y), hx: mix(hx, other.hx), hy: mix(hy, other.hy), wide: mix(wide, other.wide), light: mix(light, other.light))
    }

    /// `gone` runs from 0 to 1 while the pieces gather in the middle and go out.
    func draw(_ canvas: GraphicsContext, _ area: CGSize, scale: Double, gone: Double = 0) {
        let near = pow(1 - gone, 3)
        let middle = CGPoint(x: area.width / 2 + x * near * scale, y: area.height / 2 + y * near * scale)
        let end = CGSize(width: hx * near * scale, height: hy * near * scale), thick = wide * scale
        var canvas = canvas
        canvas.opacity = max(0, min(1, light)) * (1 - gone * gone)
        if hypot(end.width, end.height) * 2 < thick {
            canvas.fill(Path(ellipseIn: CGRect(x: middle.x - thick / 2, y: middle.y - thick / 2, width: thick, height: thick)), with: .foreground)
        } else {
            var line = Path()
            line.move(to: CGPoint(x: middle.x - end.width, y: middle.y - end.height))
            line.addLine(to: CGPoint(x: middle.x + end.width, y: middle.y + end.height))
            canvas.stroke(line, with: .foreground, style: StrokeStyle(lineWidth: thick, lineCap: .butt))
        }
    }
}

enum Figure: CaseIterable {
    case orbit, ring, wave, bloom, snake, shuffle, gem, bounce

    func pieces(_ t: Double) -> [Piece] {
        if self == .shuffle { return Self.shuffled(t) }
        return (0..<8).map { n in
            let i = Double(n), turn = 2 * Double.pi * i / 8
            switch self {
            case .orbit:  // they catch up with each other
                let angle = t * 2.6 + turn * 0.75 + 0.8 * sin(t * 1.7 + i * 0.6)
                return .dot(0.78 * cos(angle), 0.78 * sin(angle), 0.3, 0.45 + 0.07 * i)
            case .ring:  // the facets light up in turn
                return .facet(turn, away: 0.76, light: Piece.trail(t / 1.1, n))
            case .wave:
                return .dot(-0.88 + 0.251 * i, 0.5 * sin(t * 5 - i * 0.75), 0.24, 0.65 + 0.35 * cos(t * 5 - i * 0.75))
            case .bloom:
                let out = 0.5 - 0.5 * cos(t * 2.7), angle = turn + t * 0.6
                return .dot((0.14 + 0.7 * out) * cos(angle), (0.14 + 0.7 * out) * sin(angle), 0.34 - 0.08 * out, 0.6 + 0.4 * out)
            case .snake:  // along a figure of eight
                let place = t * 2.5 - i * 0.24
                return .dot(0.88 * sin(place), 0.5 * sin(2 * place), 0.36 - 0.025 * i, 1 - 0.09 * i)
            case .gem:  // turns and shimmers
                let angle = turn + t * 0.8, glow = 0.5 + 0.5 * sin(angle * 2 - t * 4)
                return .facet(angle, away: 0.76, light: 0.25 + 0.75 * glow * glow)
            case .bounce, .shuffle:
                let hop = abs(sin(t * 3.4 - i * 0.36))
                return .dot(-0.88 + 0.251 * i, 0.55 - 0.95 * hop, 0.24, 0.6 + 0.4 * hop)
            }
        }
    }

    /// Eight dots on a grid of nine places: each step one slides into the gap.
    private static func shuffled(_ t: Double) -> [Piece] {
        func spot(_ p: Int) -> (x: Double, y: Double) { ((Double(p % 3) - 1) * 0.68, (Double(p / 3) - 1) * 0.68) }
        var place = [0, 1, 2, 3, 5, 6, 7, 8], gap = 4, last = 9
        let step = 0.34, steps = Int(max(0, t) / step)
        var out: [Piece] = []
        for n in 0...steps {
            let near = (0..<9).filter { $0 != last && abs($0 / 3 - gap / 3) + abs($0 % 3 - gap % 3) == 1 }
            let from = near[(n * 7 + n / 3 + 1) % near.count], who = place.firstIndex(of: from) ?? 0
            if n == steps {
                out = place.map { let p = spot($0); return .dot(p.x, p.y, 0.36, 0.85) }
                let share = min(1, (t / step - Double(steps)) * 1.3), eased = 1 - pow(1 - share, 3), a = spot(from), b = spot(gap)
                out[who].x = a.x + (b.x - a.x) * eased; out[who].y = a.y + (b.y - a.y) * eased; out[who].light = 1
            }
            place[who] = gap
            last = gap; gap = from
        }
        return out
    }
}
