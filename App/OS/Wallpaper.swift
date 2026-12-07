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
        let r = size.width * 0.42
        let c = CGPoint(x: size.width / 2, y: size.height * 0.78)
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: rect.insetBy(dx: -30, dy: -30)), with: .radialGradient(
            Gradient(colors: [EW.cyan.opacity(0.18), .clear]), center: c, startRadius: r * 0.8, endRadius: r + 40))
        ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [Color(red: 0.05, green: 0.25, blue: 0.5), Color(red: 0.01, green: 0.05, blue: 0.15)]),
            center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.3), startRadius: 0, endRadius: r * 1.3))
        // Rotating meridians
        for i in 0..<10 {
            let phase = (Double(i) / 10 + t * 0.02).truncatingRemainder(dividingBy: 1)
            let w = r * 2 * abs(cos(phase * .pi))
            var p = Path()
            p.addEllipse(in: CGRect(x: c.x - w / 2, y: c.y - r, width: w, height: r * 2))
            ctx.stroke(p, with: .color(EW.cyan.opacity(0.12)), lineWidth: 0.7)
        }
        for i in 1..<6 {
            let y = c.y - r + r * 2 * Double(i) / 6
            let half = sqrt(max(0, r * r - pow(y - c.y, 2)))
            var p = Path()
            p.move(to: CGPoint(x: c.x - half, y: y)); p.addLine(to: CGPoint(x: c.x + half, y: y))
            ctx.stroke(p, with: .color(EW.cyan.opacity(0.1)), lineWidth: 0.7)
        }
    }

    private func drawWeb(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let origin = CGPoint(x: size.width * 0.5, y: size.height * 0.2)
        let spokes = 16
        let maxR = max(size.width, size.height)
        for i in 0..<spokes {
            let a = Double(i) / Double(spokes) * 2 * .pi + t * 0.01
            var p = Path()
            p.move(to: origin)
            p.addLine(to: CGPoint(x: origin.x + cos(a) * maxR, y: origin.y + sin(a) * maxR))
            ctx.stroke(p, with: .color(EW.red.opacity(0.18)), lineWidth: 0.8)
        }
        for ring in 1..<14 {
            let rr = Double(ring) * 48 + (t * 8).truncatingRemainder(dividingBy: 48)
            var p = Path()
            for i in 0...spokes {
                let a = Double(i) / Double(spokes) * 2 * .pi + t * 0.01
                let sag = 0.92 + 0.08 * cos(Double(i) * 2)
                let pt = CGPoint(x: origin.x + cos(a) * rr * sag, y: origin.y + sin(a) * rr * sag)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            let fade = max(0, 1 - rr / maxR)
            ctx.stroke(p, with: .color((ring % 2 == 0 ? EW.blue : EW.red).opacity(0.25 * fade)), lineWidth: 0.8)
        }
    }

    private func drawStars(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        var rng = SeededRandom(seed: 7)
        for _ in 0..<160 {
            let x = rng.next() * size.width, y = rng.next() * size.height
            let tw = 0.4 + 0.6 * abs(sin(t * (0.5 + rng.next()) + rng.next() * 6))
            let s = 0.6 + rng.next() * 1.6
            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: s, height: s)), with: .color(.white.opacity(tw * 0.8)))
        }
    }

    private func drawAurora(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        for band in 0..<4 {
            var p = Path()
            let baseY = size.height * (0.15 + Double(band) * 0.08)
            p.move(to: CGPoint(x: 0, y: baseY))
            for x in stride(from: 0.0, through: size.width, by: 8) {
                let y = baseY + sin(x / 60 + t * 0.4 + Double(band)) * 30 + sin(x / 23 + t * 0.7) * 10
                p.addLine(to: CGPoint(x: x, y: y))
            }
            p.addLine(to: CGPoint(x: size.width, y: baseY + 160)); p.addLine(to: CGPoint(x: 0, y: baseY + 160)); p.closeSubpath()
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
