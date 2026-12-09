import AppKit

/// Timing for a temporary mark: it rests with a soft halo and an occasional sheen, then fades out.
struct InkFade {
    let elapsed: Double
    let lifetime: Double
    /// A continuously running clock, in seconds, that drives the sheen.
    let time: Double
    let reduceMotion: Bool

    /// Space around a mark that its halo can reach.
    static let margin: CGFloat = 32

    static func fadeDuration(for lifetime: Double) -> Double { min(0.9, lifetime * 0.45) }

    private var fadeDuration: Double { Self.fadeDuration(for: lifetime) }

    /// 0 while the mark rests, rising to 1 as it fades out.
    var dissolve: CGFloat {
        let start = lifetime - fadeDuration
        return CGFloat(min(max((elapsed - start) / fadeDuration, 0), 1))
    }
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}

extension InkColor {
    /// A luminous tint for the halo; dark ink glows violet so it reads on light and dark backgrounds.
    var glowColor: NSColor {
        switch self {
        case .black: NSColor(srgbRed: 0.62, green: 0.55, blue: 1, alpha: 1)
        case .white: .white
        default: nsColor.blended(withFraction: 0.25, of: .white) ?? nsColor
        }
    }
}

extension DrawingMark {
    func drawFading(_ fade: InkFade, in context: CGContext, bounds: CGRect) {
        let dissolve = fade.dissolve
        // Ease out so the ink lingers briefly, then clears smoothly.
        let eased = dissolve * dissolve * (3 - 2 * dissolve)
        let glow = color.glowColor
        let layerRect = visualBounds(in: bounds).insetBy(dx: -InkFade.margin, dy: -InkFade.margin)

        // Draw the ink as one layer so the halo and the fade apply to the whole mark.
        context.saveGState()
        context.setAlpha(1 - eased)
        context.setShadow(offset: .zero, blur: 9 + 12 * eased,
                          color: glow.withAlphaComponent(0.5 * (1 - 0.4 * eased)).cgColor)
        context.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
        draw(in: context, bounds: bounds)
        context.endTransparencyLayer()
        context.restoreGState()

        if !fade.reduceMotion, dissolve == 0 {
            drawSheen(at: fade.time, in: context, bounds: bounds)
        }
    }

    /// A soft band of light that glides along the ink every couple of seconds.
    private func drawSheen(at time: Double, in context: CGContext, bounds: CGRect) {
        let trace = trace(in: bounds)
        let segments = zip(trace, trace.dropFirst()).map { ($0, $1, hypot($1.x - $0.x, $1.y - $0.y)) }
        let length = segments.reduce(0) { $0 + $1.2 }
        guard length > 8 else { return }

        let travel = min(max(Double(length) / 650, 0.55), 1.4)
        let period = travel + 1.3
        // Offset each mark's cycle so several marks don't shimmer in unison.
        let offset = Double(abs(id.hashValue % 1000)) / 1000 * period
        let progress = (time + offset).truncatingRemainder(dividingBy: period) / travel
        guard progress < 1 else { return }

        let target = CGFloat(progress) * length
        var travelled: CGFloat = 0
        var center = trace[0]
        for (a, b, segment) in segments {
            if travelled + segment >= target, segment > 0 {
                let t = (target - travelled) / segment
                center = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                break
            }
            travelled += segment
            center = b
        }

        // Ease the sheen in and out at the ends of its pass.
        let strength = CGFloat(sin(.pi * progress)) * (tool == .highlighter ? 0.35 : 0.6)
        let radius = min(max(28, visualBounds(in: bounds).width * 0.06), 60)
        let colors = [NSColor.white.withAlphaComponent(strength).cgColor,
                      NSColor.white.withAlphaComponent(0).cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colors, locations: [0, 1]) else { return }

        context.saveGState()
        context.addPath(inkShape(in: bounds))
        context.clip()
        context.setBlendMode(.plusLighter)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: radius, options: [])
        context.restoreGState()
    }
}
