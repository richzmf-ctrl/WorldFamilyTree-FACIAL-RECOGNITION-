import SwiftUI

/// Animated cinematic wallpapers drawn with Canvas (no image assets required).
struct AnimatedWallpaper: View {
    let style: WallpaperStyle
    var reduceMotion = false

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1 / 30, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(colors: [Color(red: 0.01, green: 0.02, blue: 0.08), Color(red: 0.02, green: 0.05, blue: 0.16), .black]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
                switch style {
                case .webGrid: drawWeb(ctx, size, t)
                case .starfield: drawStars(ctx, size, t)
                case .aurora: drawAurora(ctx, size, t)
                }
                drawGlobe(ctx, size, t)
            }
        }
        .ignoresSafeArea()
    }

    private func drawGlobe(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let W = Double(size.width), H = Double(size.height)
        let r: Double = W * 0.42
        let cx: Double = W / 2, cy: Double = H * 0.78
        let c = CGPoint(x: cx, y: cy)
        let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: rect.insetBy(dx: -30, dy: -30)), with: .radialGradient(
            Gradient(colors: [EW.cyan.opacity(0.18), .clear]), center: c, startRadius: r * 0.8, endRadius: r + 40))
        ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [Color(red: 0.05, green: 0.25, blue: 0.5), Color(red: 0.01, green: 0.05, blue: 0.15)]),
            center: CGPoint(x: cx - r * 0.3, y: cy - r * 0.3), startRadius: 0, endRadius: r * 1.3))
        for i in 0..<10 {
            let phase: Double = (Double(i) / 10 + t * 0.02).truncatingRemainder(dividingBy: 1)
            let w: Double = r * 2 * abs(cos(phase * Double.pi))
            var p = Path()
            p.addEllipse(in: CGRect(x: cx - w / 2, y: cy - r, width: w, height: r * 2))
            ctx.stroke(p, with: .color(EW.cyan.opacity(0.12)), lineWidth: 0.7)
        }
        for i in 1..<6 {
            let y: Double = cy - r + r * 2 * Double(i) / 6
            let dy: Double = y - cy
            let half: Double = (max(0, r * r - dy * dy)).squareRoot()
            var p = Path()
            p.move(to: CGPoint(x: cx - half, y: y)); p.addLine(to: CGPoint(x: cx + half, y: y))
            ctx.stroke(p, with: .color(EW.cyan.opacity(0.1)), lineWidth: 0.7)
        }
    }

    private func drawWeb(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let origin = CGPoint(x: size.width * 0.5, y: size.height * 0.2)
        let spokes = 16
        let maxR = Double(max(size.width, size.height))
        for i in 0..<spokes {
            let a = Double(i) / Double(spokes) * 2 * .pi + t * 0.01
            var p = Path()
            p.move(to: origin)
            p.addLine(to: CGPoint(x: Double(origin.x) + cos(a) * maxR, y: Double(origin.y) + sin(a) * maxR))
            ctx.stroke(p, with: .color(EW.red.opacity(0.18)), lineWidth: 0.8)
        }
        for ring in 1..<14 {
            let rr = Double(ring) * 48 + (t * 8).truncatingRemainder(dividingBy: 48)
            var p = Path()
            for i in 0...spokes {
                let a = Double(i) / Double(spokes) * 2 * .pi + t * 0.01
                let sag = 0.92 + 0.08 * cos(Double(i) * 2)
                let pt = CGPoint(x: Double(origin.x) + cos(a) * rr * sag, y: Double(origin.y) + sin(a) * rr * sag)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            let fade = max(0, 1 - rr / maxR)
            ctx.stroke(p, with: .color((ring % 2 == 0 ? EW.blue : EW.red).opacity(0.25 * fade)), lineWidth: 0.8)
        }
    }

    private func drawStars(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        var rng = SeededRandom(seed: 7)
        for _ in 0..<160 {
            let x: Double = rng.next() * Double(size.width), y: Double = rng.next() * Double(size.height)
            let tw: Double = 0.4 + 0.6 * abs(sin(t * (0.5 + rng.next()) + rng.next() * 6))
            let s: Double = 0.6 + rng.next() * 1.6
            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: s, height: s)), with: .color(.white.opacity(tw * 0.8)))
        }
    }

    private func drawAurora(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let W = Double(size.width), H = Double(size.height)
        for band in 0..<4 {
            var p = Path()
            let baseY: Double = H * (0.15 + Double(band) * 0.08)
            p.move(to: CGPoint(x: 0, y: baseY))
            var x: Double = 0
            while x <= W {
                let y: Double = baseY + sin(x / 60 + t * 0.4 + Double(band)) * 30 + sin(x / 23 + t * 0.7) * 10
                p.addLine(to: CGPoint(x: x, y: y))
                x += 8
            }
            p.addLine(to: CGPoint(x: W, y: baseY + 160)); p.addLine(to: CGPoint(x: 0, y: baseY + 160)); p.closeSubpath()
            let color = band % 2 == 0 ? EW.green : EW.cyan
            ctx.fill(p, with: .linearGradient(Gradient(colors: [color.opacity(0.22), .clear]),
                                             startPoint: CGPoint(x: 0, y: baseY - 30), endPoint: CGPoint(x: 0, y: baseY + 160)))
        }
    }
}

struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}
