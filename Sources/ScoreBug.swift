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
    static let height: CGFloat = 16
    private static let logoSide: CGFloat = 13
    private static let nameFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let scoreFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let nextFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let ink = NSColor(white: 0.08, alpha: 1)

    /// One team's half, from the outer edge to the middle.
    fileprivate struct Half: Equatable {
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

    /// A match's score, measured and ready to draw.
    struct Content: Equatable {
        /// Changes when there is another match or score to show.
        let id: String
        fileprivate let home, away: Half
        fileprivate var homeWidth, awayWidth, dotsWidth: CGFloat
        /// The width of the whole image. The score is at its right.
        fileprivate(set) var room: CGFloat
        /// The number of matches that take turns, and which of them this is.
        fileprivate let count: Int
        fileprivate var turn: CGFloat

        /// With the widths it has part of the way from `old`.
        func moved(from old: Content, progress: CGFloat) -> Content {
            func between(_ value: KeyPath<Content, CGFloat>) -> CGFloat {
                old[keyPath: value] + (self[keyPath: value] - old[keyPath: value]) * progress
            }
            var result = self
            result.homeWidth = between(\.homeWidth)
            result.awayWidth = between(\.awayWidth)
            result.dotsWidth = between(\.dotsWidth)
            if old.count == count { result.turn = between(\.turn) }
            return result
        }
    }

    /// `queue` has the matches that take turns. If there are several, dots show which one this is. All of them get room
    /// for the widest one: macOS moves the right edge back and forth when a menu bar item changes its width.
    static func content(_ match: Match, among queue: [Match] = [], layout: ScoreLayout) -> Content {
        let home = half(match.home, layout), away = half(match.away, layout)
        let count = queue.count > 1 ? queue.count : 0
        let turn = queue.firstIndex { $0.id == match.id } ?? 0
        let dotsWidth: CGFloat = count == 0 ? 0 : 7
        let widths = queue.map { half($0.home, layout).width + 1 + half($0.away, layout).width }
        return Content(
            id: "\(match.id) \(match.home.score ?? 0)–\(match.away.score ?? 0) \(turn)/\(count) \(layout.rawValue)",
            home: home, away: away,
            homeWidth: home.width, awayWidth: away.width, dotsWidth: dotsWidth,
            room: (widths.max() ?? home.width + 1 + away.width) + dotsWidth,
            count: count, turn: CGFloat(turn)
        )
    }

    static func image(_ match: Match, layout: ScoreLayout) -> NSImage {
        let content = content(match, layout: layout)
        return NSImage(size: NSSize(width: content.room, height: height), flipped: false) { _ in
            draw(content)
            return true
        }
    }

    /// The next match, on a faint background. macOS gives it the same color as the other icons in the menu bar.
    static func image(_ nextMatch: String) -> NSImage {
        let title = text(nextMatch, nextFont), size = title.size(), margin = padding + 1
        let image = NSImage(size: NSSize(width: ceil(size.width) + 2 * margin, height: height), flipped: false) { bounds in
            NSColor(white: 0, alpha: 0.15).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            title.draw(at: NSPoint(x: margin, y: (bounds.height - size.height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// `progress` is how far it has come from `old`, 0 to 1.
    static func draw(_ new: Content, from old: Content? = nil, progress: CGFloat = 1) {
        let old = old ?? new
        let current = new.moved(from: old, progress: progress)
        let right = current.room - current.dotsWidth
        let scoreWidth = current.homeWidth + 1 + current.awayWidth
        let bounds = NSRect(x: right - scoreWidth, y: 0, width: scoreWidth, height: height)
        let middle = bounds.minX + current.homeWidth
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if new.count > 0 { drawDots(new.count, current: current.turn, x: current.room - 3, isDark: isDark) }
        let outline = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        outline.addClip()
        NSColor(white: isDark ? 0.88 : 1, alpha: 1).setFill()
        // Not under the rounded corners, where it would shine through the edges of the teams' blocks.
        bounds.insetBy(dx: 4, dy: 0).fill()
        ink.withAlphaComponent(0.25).setFill()
        NSRect(x: middle, y: 0, width: 1, height: height).fill()
        draw(new.home, from: old.home, progress, outer: bounds.minX, inner: middle, direction: 1)
        draw(new.away, from: old.away, progress, outer: right, inner: middle + 1, direction: -1)
        if !isDark {
            NSColor(white: 0, alpha: 0.2).setStroke()
            outline.stroke()
        }
    }

    /// From the top down. More than four don't fit, so then it is a thin line with the current part lit.
    private static func drawDots(_ count: Int, current: CGFloat, x: CGFloat, isDark: Bool) {
        let color = NSColor(white: isDark ? 1 : 0, alpha: 1)
        func fill(_ y: CGFloat, _ length: CGFloat, _ alpha: CGFloat) {
            color.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 3, height: length), xRadius: 1.5, yRadius: 1.5).fill()
        }
        if count > 4 {
            let part = height / CGFloat(count), length = max(part, 4)
            fill(0, height, 0.3)
            fill((height - length) * (1 - current / CGFloat(count - 1)), length, 1)
            return
        }
        let top = (height + CGFloat(count) * 4 - 1) / 2 - 3
        for index in 0..<count {
            let light = max(0, 1 - abs(CGFloat(index) - current))
            fill(top - CGFloat(index) * 4, 3, 0.35 + 0.65 * light)
        }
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

    /// `outer` and `inner` are the half's edges. `direction` is 1 for the home team, which goes from left to right, and
    /// -1 for the away team.
    private static func draw(
        _ new: Half, from old: Half, _ progress: CGFloat, outer: CGFloat, inner: CGFloat, direction: CGFloat
    ) {
        let blockWidth = old.blockWidth + (new.blockWidth - old.blockWidth) * progress
        let block = NSRect(x: min(outer, outer + direction * blockWidth), y: 0, width: blockWidth, height: height)
        old.color.mixed(with: new.color, progress: progress).setFill()
        block.fill()

        /// The old one fades out before the new one fades in. What is the same in both stays.
        func fade<Item: Equatable>(_ old: Item?, _ new: Item?, draw: (Item) -> Void) {
            let isSame = old == new
            guard let item = isSame || progress >= 0.5 ? new : old else { return }
            let context = NSGraphicsContext.current?.cgContext
            context?.setAlpha(isSame ? 1 : abs(2 * progress - 1))
            draw(item)
            context?.setAlpha(1)
        }
        /// `edge` is the side of the text that stays in place, and `direction` is where the text goes from there.
        func put(_ text: NSAttributedString, at edge: CGFloat, direction: CGFloat) {
            let size = text.size(), width = ceil(size.width)
            text.draw(at: NSPoint(x: min(edge, edge + direction * width), y: (height - size.height) / 2))
        }

        fade(old.logo, new.logo) { logo in
            logo.draw(in: NSRect(
                x: block.midX - logo.size.width / 2, y: block.midY - logo.size.height / 2,
                width: logo.size.width, height: logo.size.height
            ))
        }
        fade(old.name, new.name) { put($0, at: outer + direction * (blockWidth + padding), direction: direction) }
        fade(old.score, new.score) { put($0, at: inner - direction * padding, direction: -direction) }
    }
}

/// Shows a score in the menu bar, and glides from one to the next.
///
/// macOS draws a menu bar item many times over whenever it changes, so changing it for every frame is slow. Instead, the
/// glide is a film that is drawn beforehand and played by Core Animation, in place of a still that changes only once.
@MainActor
final class ScoreView: NSView {
    private static let duration: TimeInterval = 0.35
    private static let frames = 21
    private let still = Still()
    private let film = CALayer()
    private var content: ScoreBug.Content? { still.content }
    /// What the latest glide started from, and when.
    private var start: ScoreBug.Content?
    private var startedAt: TimeInterval = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(still)
        film.zPosition = 1
        layer?.addSublayer(film)
        // Stays in the middle of the button.
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Clicks go to the button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private final class Still: NSView {
        var content: ScoreBug.Content? {
            didSet { needsDisplay = true }
        }

        override func draw(_ dirtyRect: NSRect) {
            if let content = content { ScoreBug.draw(content) }
        }
    }

    func show(_ new: ScoreBug.Content, in button: NSButton) {
        guard new != content else { return }
        let old = position
        let isOther = new.id != content?.id
        still.content = new
        if superview == nil || frame.width != new.room {
            // An empty image makes the button as wide as the score.
            button.image = NSImage(size: NSSize(width: new.room, height: ScoreBug.height))
            frame = NSRect(
                x: button.bounds.midX - new.room / 2, y: button.bounds.midY - ScoreBug.height / 2,
                width: new.room, height: ScoreBug.height
            )
            still.frame = bounds
            if superview == nil { button.addSubview(self) }
        }
        guard isOther else { return }
        stopGlide()
        // A wider score doesn't fit in the film.
        if let old = old, old.room <= new.room, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            glide(from: old, to: new)
        }
    }

    /// For when something else takes the score's place.
    func hide() {
        stopGlide()
        removeFromSuperview()
        still.content = nil
    }

    private func stopGlide() {
        film.removeAllAnimations()
        still.layer?.removeAllAnimations()
        start = nil
    }

    private func glide(from old: ScoreBug.Content, to new: ScoreBug.Content) {
        var images: [CGImage] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            images = (0..<Self.frames).compactMap {
                image(of: new, from: old, progress: Self.eased(CGFloat($0) / CGFloat(Self.frames)))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        film.frame = bounds
        let play = CAKeyframeAnimation(keyPath: "contents")
        play.values = images
        play.calculationMode = .discrete
        play.duration = Self.duration
        film.add(play, forKey: "glide")
        // Out of sight meanwhile.
        let hide = CABasicAnimation(keyPath: "opacity")
        hide.fromValue = 0
        hide.toValue = 0
        hide.duration = Self.duration
        still.layer?.add(hide, forKey: "glide")
        CATransaction.commit()
        start = old
        startedAt = ProcessInfo.processInfo.systemUptime
    }

    private func image(of new: ScoreBug.Content, from old: ScoreBug.Content, progress: CGFloat) -> CGImage? {
        let scale = window?.backingScaleFactor ?? 2
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: Int(new.room * scale), height: Int(ScoreBug.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ScoreBug.draw(new, from: old, progress: progress)
        return context.makeImage()
    }

    /// The score as it looks now, which may be in the middle of a glide.
    private var position: ScoreBug.Content? {
        guard let start = start else { return content }
        let time = (ProcessInfo.processInfo.systemUptime - startedAt) / Self.duration
        return time < 1 ? content?.moved(from: start, progress: Self.eased(time)) : content
    }

    private static func eased(_ time: CGFloat) -> CGFloat { time * time * (3 - 2 * time) }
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

    /// Unlike `blended(withFraction:of:)`, this stays in sRGB, so that it ends at exactly the other color.
    func mixed(with other: NSColor, progress: CGFloat) -> NSColor {
        guard let old = usingColorSpace(.sRGB), let new = other.usingColorSpace(.sRGB) else { return other }
        func between(_ part: KeyPath<NSColor, CGFloat>) -> CGFloat {
            old[keyPath: part] + (new[keyPath: part] - old[keyPath: part]) * progress
        }
        return NSColor(
            srgbRed: between(\.redComponent), green: between(\.greenComponent), blue: between(\.blueComponent), alpha: 1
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
