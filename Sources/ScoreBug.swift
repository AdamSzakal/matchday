import AppKit

/// How the menu bar shows a score.
enum ScoreLayout: String, CaseIterable, Identifiable {
    case names = "Names"
    case logos = "Logos"
    case logosAndNames = "Logos and names"
    var id: String { rawValue }

    /// Short, as the control can make every choice as wide as the longest one.
    var title: String { self == .logosAndNames ? "Both" : rawValue }
}

private let padding: CGFloat = 5

/// Draws a score like the ones on TV: a block in each team's color, with the scores between them.
@MainActor
enum ScoreBug {
    private static let height: CGFloat = 16
    private static let logoSide: CGFloat = 13
    private static let nameFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let scoreFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let ink = NSColor(white: 0.08, alpha: 1)

    /// One team's half, from the outer edge to the middle.
    private struct Half {
        let color: NSColor
        let logo: NSImage?
        let name: NSAttributedString?
        let score: NSAttributedString

        var blockWidth: CGFloat { logo == nil ? 8 : 18 }
        var width: CGFloat {
            let nameWidth = name.map { ceil($0.size().width) + padding + 2 } ?? 0
            return blockWidth + nameWidth + padding + ceil(score.size().width) + padding
        }
    }

    static func image(_ match: Match, layout: ScoreLayout) -> NSImage {
        let home = half(match.home, layout), away = half(match.away, layout)
        let size = NSSize(width: home.width + 1 + away.width, height: height)
        // Drawn anew each time, as the menu bars of two screens can be light and dark at once.
        let image = NSImage(size: size, flipped: false) { bounds in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let outline = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
            outline.addClip()
            NSColor(white: isDark ? 0.88 : 1, alpha: 1).setFill()
            bounds.fill()
            ink.withAlphaComponent(0.25).setFill()
            NSRect(x: home.width, y: 0, width: 1, height: height).fill()
            draw(home, from: 0, direction: 1)
            draw(away, from: bounds.maxX, direction: -1)
            if !isDark {
                NSColor(white: 0, alpha: 0.2).setStroke()
                outline.stroke()
            }
            return true
        }
        image.cacheMode = .never
        return image
    }

    private static func half(_ side: Side, _ layout: ScoreLayout) -> Half {
        let store = CrestStore.shared
        store.load(side.team.logo)
        let color = blockColor(side.team)
        let logo = layout == .names ? nil : store.mark(side.team.logo, side: logoSide, isWhite: color.luminance < 0.6)
        // The name also stands in for a logo that hasn't loaded, or that the team doesn't have.
        let showsName = layout != .logos || logo == nil
        return Half(
            color: color, logo: logo,
            name: showsName ? text(side.team.abbreviation, nameFont) : nil,
            score: text("\(side.score ?? 0)", scoreFont)
        )
    }

    /// The feed's color, unless that is black, white or gray and there is a more telling one.
    private static func blockColor(_ team: Team) -> NSColor {
        let given = (team.colors ?? []).compactMap { NSColor(hex: $0) }
        return given.first { !$0.isNeutral } ?? CrestStore.shared.mainColor(team.logo) ?? given.first ?? .darkGray
    }

    private static func text(_ string: String, _ font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink])
    }

    /// `direction` is 1 for the home team, which goes from left to right, and -1 for the away team.
    private static func draw(_ half: Half, from edge: CGFloat, direction: CGFloat) {
        var x = edge
        /// The next `width` points.
        func take(_ width: CGFloat) -> CGFloat {
            defer { x += direction * width }
            return min(x, x + direction * width)
        }

        let block = NSRect(x: take(half.blockWidth), y: 0, width: half.blockWidth, height: height)
        half.color.setFill()
        block.fill()
        if let logo = half.logo {
            logo.draw(in: NSRect(
                x: block.midX - logo.size.width / 2, y: block.midY - logo.size.height / 2,
                width: logo.size.width, height: logo.size.height
            ))
        }
        for text in [half.name, half.score].compactMap({ $0 }) {
            _ = take(padding)
            let size = text.size()
            text.draw(at: NSPoint(x: take(ceil(size.width)), y: (height - size.height) / 2))
            if text === half.name { _ = take(2) }
        }
    }
}

/// A logo's pixels, for drawing it in one color and for finding its main color.
struct LogoPixels {
    private let bitmap: NSBitmapImageRep
    private var count: Int { bitmap.pixelsWide * bitmap.pixelsHigh }

    @MainActor
    init?(_ image: NSImage) {
        let scale = 256 / max(image.size.width, image.size.height)
        guard let bitmap = CrestStore.bitmap(
            width: image.size.width * scale, height: image.size.height * scale, draw: { image.draw(in: $0) }
        ), bitmap.bitmapData != nil else { return nil }
        self.bitmap = bitmap
    }

    /// Calls `body` with each pixel's red, green, blue and alpha, 0 to 1.
    private func forEach(_ body: (Int, Double, Double, Double, Double) -> Void) {
        guard let data = bitmap.bitmapData else { return }
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let pixel = data + y * bitmap.bytesPerRow + x * 4
                let alpha = Double(pixel[3]) / 255
                // The colors are stored multiplied by alpha.
                func value(_ index: Int) -> Double { alpha > 0 ? min(1, Double(pixel[index]) / 255 / alpha) : 0 }
                body(y * bitmap.pixelsWide + x, value(0), value(1), value(2), alpha)
            }
        }
    }

    /// The logo in solid white or black. What shows its details is transparency: a white logo is see-through where
    /// the original is dark, and a black one where it is light.
    @MainActor
    func mark(isWhite: Bool) -> NSImage? {
        var luminances: [Double] = []
        forEach { _, red, green, blue, alpha in
            if alpha > 0.5 { luminances.append(brightness(red, green, blue)) }
        }
        guard !luminances.isEmpty else { return nil }
        luminances.sort()
        let darkest = luminances[luminances.count * 4 / 100], lightest = luminances[luminances.count * 96 / 100]
        let isOneShade = lightest - darkest < 0.12
        // A logo with gaps in it can be told by its shape, and would be too faint with much see-through.
        let isOpen = Double(luminances.count) / Double(count) < 0.5
        let faintest = isOpen ? 0.6 : 0.22

        guard let result = CrestStore.bitmap(width: bitmap.size.width, height: bitmap.size.height, draw: { _ in }),
              let output = result.bitmapData else { return nil }
        forEach { index, red, green, blue, alpha in
            var strength = 1.0
            if !isOneShade {
                var share = min(1, max(0, (brightness(red, green, blue) - darkest) / (lightest - darkest)))
                if !isWhite { share = 1 - share }
                strength = faintest + (1 - faintest) * share * share * (3 - 2 * share)
            }
            let value = UInt8(alpha * strength * 255)
            let pixel = output + index / result.pixelsWide * result.bytesPerRow + index % result.pixelsWide * 4
            for channel in 0..<3 { pixel[channel] = isWhite ? value : 0 }
            pixel[3] = value
        }
        let image = NSImage(size: result.size)
        image.addRepresentation(result)
        return image
    }

    /// The most common strong color, or nil if the logo is black, white or gray.
    var mainColor: NSColor? {
        struct Sum { var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0 }
        var sums: [Int: Sum] = [:]
        forEach { _, red, green, blue, alpha in
            let high = max(red, green, blue), weight = high - min(red, green, blue)
            guard alpha > 0.8, high > 0.2, weight / high > 0.35 else { return }
            let key = Int(red * 5.99) * 36 + Int(green * 5.99) * 6 + Int(blue * 5.99)
            var sum = sums[key] ?? Sum()
            sum.red += red * weight
            sum.green += green * weight
            sum.blue += blue * weight
            sum.weight += weight
            sums[key] = sum
        }
        return sums.values.max { $0.weight < $1.weight }.map {
            NSColor(srgbRed: $0.red / $0.weight, green: $0.green / $0.weight, blue: $0.blue / $0.weight, alpha: 1)
        }
    }
}

private func brightness(_ red: Double, _ green: Double, _ blue: Double) -> Double {
    0.299 * red + 0.587 * green + 0.114 * blue
}

/// For colors made of red, green and blue.
private extension NSColor {
    convenience init?(hex: String) {
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1
        )
    }

    var luminance: Double {
        guard let color = usingColorSpace(.sRGB) else { return 0 }
        return brightness(color.redComponent, color.greenComponent, color.blueComponent)
    }

    /// Close to black, white or gray.
    var isNeutral: Bool {
        guard let color = usingColorSpace(.sRGB) else { return true }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        return (parts.max() ?? 0) - (parts.min() ?? 0) < 0.12
    }
}
