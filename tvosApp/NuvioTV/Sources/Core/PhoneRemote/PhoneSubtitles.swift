import AetherEngine
import ImageIO
import SwiftUI

/// The subtitles over the video of the page: the lines around the place in it and their look, as the player's own layer
/// has them (`PlayerSubtitleOverlay`). The page draws them itself, by the time of its video.
///
/// Styled ASS subtitles come as plain text: their signs, effects and fonts are libass's, which draws only on the TV.
@MainActor
final class PhoneSubtitles {
    /// The pictures of picture subtitles, by `mark`: a data address each.
    private(set) var pictures: [String: String] = [:]
    private var making: [String: Task<Void, Never>] = [:]

    /// A minute or two at a time, so that a line that came late over a busy network is still in time. Nothing changes in
    /// between, and what stays the same isn't sent again.
    nonisolated static let step = 30.0, before = 30.0, after = 150.0
    /// Pictures are larger: only the ones that come soon.
    nonisolated static let soon = 20.0

    /// One subtitle: its lines by the time of the source, and how much later they are shown.
    struct Track {
        var cues: [SubtitleCue] = []
        var delay = 0.0
        /// Lines of an ASS script, with its marks.
        var isStyled = false
    }

    /// - Parameter shift: what separates the time of the subtitles from the time of the page's video.
    func lines(of player: PlayerViewModel, shift: Double) -> [String: Any] {
        guard let controller = player.aetherController else { return ["l": []] }
        let layer = controller.subtitleOverlayState, delay = Double(player.subtitleDelayMs) / 1000, translation = controller.subtitleTranslationState
        return lines(
            of: Track(cues: layer.cues, delay: layer.primaryAppliesDelay ? delay : 0, isStyled: layer.isASSActive),
            and: Track(cues: layer.secondaryCues, delay: layer.secondaryAppliesDelay ? delay : 0, isStyled: layer.isSecondaryASSActive),
            around: layer.sourceTime, shift: shift, place: player.secondarySubtitlePosition, style: player.subtitleStyle, translated: { translation.translatedText(for: $0) })
    }

    func lines(
        of first: Track, and second: Track, around time: Double, shift: Double, place: DualSubtitlePosition, style: SubtitleStyle, translated: @escaping (SubtitleCue) -> String? = { _ in nil }
    ) -> [String: Any] {
        let strips = ProfileSettings.current.object(forKey: SettingsKey.subtitleStripSDH) as? Bool ?? false
        let isTop = style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame
        let place = place.resolvedPlacement(primaryHasPlainBottomText: !first.isStyled && !first.cues.isEmpty, primaryIsTopAligned: isTop)
        var kept: Set<String> = []
        func side(_ track: Track, second: Int?, translated: (SubtitleCue) -> String?) -> [[String: Any]] {
            let now = time - track.delay, turned = PreFlippedSubtitles.detect(in: track.cues)
            var seen: Set<String> = []
            return Self.around(track.cues, now).compactMap { cue in
                guard var line = Self.line(cue, isStyled: track.isStyled, strips: strips, translated: translated(cue)) else { return nil }
                line["a"] = Self.short(cue.startTime + track.delay - shift)
                line["z"] = Self.short(cue.endTime + track.delay - shift)
                if let second { line["w"] = second }
                if turned, let text = line["t"] as? String {
                    let right = NSMutableAttributedString(string: text)
                    PreFlippedSubtitles.unflip(right)
                    (line["t"], line["r"]) = (right.string, nil)
                }
                if case .image(let image) = cue.body {
                    let mark = Self.mark(cue, second != nil)
                    line["p"] = mark
                    guard cue.endTime > now - 2, cue.startTime < now + Self.soon else { return line }
                    kept.insert(mark)
                    draw(image.cgImage, mark)
                } else if track.isStyled, !seen.insert("\(line["t"] ?? "")|\(line["a"] ?? "")|\(line["z"] ?? "")").inserted {
                    // Layers of one line, each with a part of its outline or shadow.
                    return nil
                }
                return line
            }
        }
        let all = side(first, second: nil, translated: translated) + side(second, second: place == .stackedAbovePrimary ? 1 : place == .top ? 2 : 3) { _ in nil }
        for mark in pictures.keys where !kept.contains(mark) { pictures[mark] = nil }
        for (mark, task) in making where !kept.contains(mark) { task.cancel(); making[mark] = nil }
        return all.isEmpty ? ["l": []] : ["l": all, "s": Self.look(style)]
    }

    func forget() {
        for task in making.values { task.cancel() }
        (pictures, making) = ([:], [:])
    }

    /// The cues of the stretch the time is in.
    nonisolated static func around(_ cues: [SubtitleCue], _ now: Double) -> [SubtitleCue] {
        let start = (now / step).rounded(.down) * step
        return Array(cues.filter { $0.endTime >= start - before && $0.startTime < start + after }.prefix(400))
    }

    /// One line without its times: its text, or where its picture lies. Nil when there is nothing to show.
    nonisolated static func line(_ cue: SubtitleCue, isStyled: Bool, strips: Bool, translated: String? = nil) -> [String: Any]? {
        if case .image(let image) = cue.body {
            let at = image.position
            var line: [String: Any] = ["x": short(at.minX, 4), "y": short(at.minY, 4), "b": short(at.width, 4), "h": short(at.height, 4)]
            if image.canvasSize.width > 0 { line["c"] = short(image.canvasSize.height / image.canvasSize.width, 4) }
            return line
        }
        guard let raw = cue.text else { return nil }
        // What stands at a point of the picture or is drawn is a sign, which plain text can't replace.
        if isStyled, raw.range(of: #"\\(pos|move|p[1-9]|clip|iclip)"#, options: .regularExpression) != nil { return nil }
        guard let whole = translated ?? (isStyled ? ASSPlainTextFallback.text(from: raw) : raw),
              let shown = strips && translated == nil ? SubtitleSDHFilter.stripped(whole) : whole,
              !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var line: [String: Any] = ["t": shown]
        if case .richText(let runs) = cue.body, translated == nil, shown == raw, runs.contains(where: { $0.isItalic || $0.isBold || $0.isUnderlined || $0.color != nil }) {
            line["r"] = runs.map { run -> [Any] in
                [run.text, (run.isItalic ? 1 : 0) + (run.isBold ? 2 : 0) + (run.isUnderlined ? 4 : 0), run.color.map { String(format: "#%02x%02x%02x", $0.r, $0.g, $0.b) } ?? ""]
            }
        }
        if isStyled, let range = raw.range(of: #"\\an[1-9]"#, options: .regularExpression) {
            line["n"] = Int(String(raw[range].suffix(1)))
        } else if let placement = cue.placement {
            line["n"] = placement.alignment ?? 2
            if let point = placement.position { (line["x"], line["y"]) = (short(point.x, 4), short(point.y, 4)) }
        }
        return line
    }

    /// The look in points of a 1920 points wide television.
    nonisolated static func look(_ style: SubtitleStyle) -> [String: Any] {
        let size = min(max(Double(style.textSize) / 100 * 55, 2), 125)
        var look: [String: Any] = [
            "f": short(size), "c": style.textColorHex, "o": short(Double(min(max(style.textOpacity, 0), 100)) / 100),
            "m": style.subMarginX, "y": style.subMarginY, "k": style.subSpacing, "n": style.fontName,
        ]
        if style.bold { look["b"] = 1 }
        if style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame { look["t"] = 1 }
        if style.outlineEnabled { look["e"] = [style.outlineColorHex, short(min(Double(min(max(style.outlineWidth, 1), 8)), max(0.5, size * 0.3)))] as [Any] }
        if style.backgroundEnabled { look["g"] = [style.backgroundColorHex, short(Double(min(max(style.backgroundOpacity, 0), 100)) / 100), Double(style.resolvedBackgroundRadius)] as [Any] }
        if style.hasShadow { look["d"] = [short(style.resolvedShadowOpacity), style.resolvedShadowSize] as [Any] }
        return look
    }

    /// An id alone may come again with another track.
    nonisolated static func mark(_ cue: SubtitleCue, _ isSecond: Bool) -> String { "\(isSecond ? "b" : "a")\(cue.id)-\(Int(cue.startTime * 100))" }

    nonisolated private static func short(_ value: Double, _ digits: Int = 2) -> Double {
        let ten = pow(10, Double(digits))
        return value.isFinite ? (value * ten).rounded() / ten : 0
    }

    private func draw(_ image: CGImage, _ mark: String) {
        guard pictures[mark] == nil, making[mark] == nil else { return }
        making[mark] = Task {
            let made = await Task.detached(priority: .utility) { () -> String? in
                let data = NSMutableData()
                guard let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(file, image, nil)
                return CGImageDestinationFinalize(file) ? "data:image/png;base64," + (data as Data).base64EncodedString() : nil
            }.value
            guard !Task.isCancelled else { return }
            making[mark] = nil
            pictures[mark] = made ?? ""
        }
    }
}
