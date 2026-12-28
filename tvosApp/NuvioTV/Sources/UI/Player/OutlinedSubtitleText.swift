import SwiftUI
import UIKit
import AetherEngine

/// The subtitle font chosen in settings (`SubtitleStyle.fontName`), as
/// `SubtitleStyle.font(size:weight:)` reads it.
enum SubtitleFontFamily: Equatable {
    case system, rounded, serif, monospaced
    case named(String)

    init(styleFontName name: String) {
        switch name {
        case "", "System": self = .system
        case "Rounded": self = .rounded
        case "Serif": self = .serif
        case "Monospace", "Monospaced": self = .monospaced
        default: self = .named(name)
        }
    }
}

/// What a host-drawn subtitle line looks like (from `SubtitleStyle`).
struct SubtitleTextAppearance: Equatable {
    var fontSize: CGFloat
    var fontFamily: SubtitleFontFamily = .system
    var bold: Bool
    var color: UIColor
    var opacity: CGFloat
    var outlineColor: UIColor
    /// How far the outline reaches past the glyph edge, in points; 0 for none.
    var outlineWidth: CGFloat
    var kerning: CGFloat
    var alignment: NSTextAlignment
}

/// Text subtitles (SRT, VTT, plain ASS fallback) as attributed strings, plus
/// the outline drawn behind them.
enum SubtitleAttributedText {
    /// `preFlipped`: the cue is from a file `PreFlippedSubtitles.detect` recognized, so its
    /// punctuation is put back.
    static func make(plain string: String, appearance: SubtitleTextAppearance,
                     preFlipped: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString(string: string, attributes: attributes(
            font: font(size: appearance.fontSize, bold: appearance.bold, italic: false, name: nil,
                       family: appearance.fontFamily),
            color: appearance.color,
            appearance: appearance
        ))
        if preFlipped { PreFlippedSubtitles.unflip(result) }
        PreFlippedSubtitles.repairRtlArtifacts(result)
        return result
    }

    /// Runs keep their own color, weight, slant, face and size (`<font size>`
    /// is a hint relative to 16, as the SwiftUI text read it); a run without
    /// its own face uses the font from settings.
    static func make(runs: [SubtitleTextRun], appearance: SubtitleTextAppearance,
                     preFlipped: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            let size = run.fontSize.map { appearance.fontSize * CGFloat($0) / 16 } ?? appearance.fontSize
            let color = run.color.map {
                UIColor(red: CGFloat($0.r) / 255, green: CGFloat($0.g) / 255, blue: CGFloat($0.b) / 255, alpha: 1)
            } ?? appearance.color
            var attrs = attributes(
                font: font(size: size, bold: run.isBold || appearance.bold, italic: run.isItalic,
                           name: run.fontName, family: appearance.fontFamily),
                color: color,
                appearance: appearance
            )
            if run.isUnderlined { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.isStruckThrough { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        if preFlipped { PreFlippedSubtitles.unflip(result) }
        PreFlippedSubtitles.repairRtlArtifacts(result)
        return result
    }

    /// The same text as stroke-only glyphs in the outline color. The stroke is
    /// centered on the glyph edge, so it is twice the outline width; the fill
    /// drawn on top covers the inner half.
    static func outline(of text: NSAttributedString, appearance: SubtitleTextAppearance) -> NSAttributedString? {
        guard appearance.outlineWidth > 0, text.length > 0 else { return nil }
        let outline = NSMutableAttributedString(attributedString: text)
        let full = NSRange(location: 0, length: outline.length)
        outline.addAttributes([
            .foregroundColor: appearance.outlineColor,
            .strokeColor: appearance.outlineColor,
        ], range: full)
        outline.enumerateAttribute(.font, in: full) { value, range, _ in
            let pointSize = (value as? UIFont)?.pointSize ?? appearance.fontSize
            // Positive: stroke only, in percent of the font size.
            outline.addAttribute(.strokeWidth, value: appearance.outlineWidth * 2 / max(pointSize, 1) * 100, range: range)
        }
        return outline
    }

    private static func attributes(font: UIFont, color: UIColor, appearance: SubtitleTextAppearance) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = appearance.alignment
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: font,
            .foregroundColor: color.withAlphaComponent(appearance.opacity),
            .kern: appearance.kerning,
            .paragraphStyle: paragraph,
        ]
    }

    /// `name` (a face from the subtitle itself) wins over the settings font;
    /// a face that isn't installed falls back to it, as `Font.custom` does.
    static func font(size: CGFloat, bold: Bool, italic: Bool, name: String?,
                     family: SubtitleFontFamily = .system) -> UIFont {
        let base = name.flatMap { UIFont(name: $0, size: size) }
            ?? familyFont(family, size: size, bold: bold)
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard traits != base.fontDescriptor.symbolicTraits,
              let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    private static func familyFont(_ family: SubtitleFontFamily, size: CGFloat, bold: Bool) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let design: UIFontDescriptor.SystemDesign
        switch family {
        case .system: return system
        case let .named(name):
            // A family from Custom Fonts goes by its regular face: a family name isn't a font name.
            return UIFont(name: name, size: size) ?? SubtitleFontFaces.font(family: name, size: size) ?? system
        case .rounded: design = .rounded
        case .serif: design = .serif
        case .monospaced: design = .monospaced
        }
        return system.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? system
    }
}

/// Hebrew and Arabic subtitles are often saved "pre-flipped", for players that lay a
/// right-to-left line out left-to-right: the punctuation that ends a line is stored at
/// its start (`.עד שהיא הופיעה`) and the dash or quote that opens it at its end
/// (`.הנה היא-`). Drawn right-to-left, as it is here, that punctuation lands on the wrong
/// side of the line, so it is put back.
enum PreFlippedSubtitles {
    private static let edgePunctuation = Set(" .,?!:;…-–—\"'()[]{}«»،؛؟\u{0640}".utf16)
    private static let sentencePunctuation = Set(".,?!:…،؛؟")
    private static let mirrored: [String: String] = [
        "(": ")", ")": "(",
        "[": "]", "]": "[",
        "{": "}", "}": "{",
        "«": "»", "»": "«",
    ]
    private static let bracketPairs: [(open: unichar, close: unichar)] = [
        (0x0028, 0x0029), // ()
        (0x005B, 0x005D), // []
        (0x007B, 0x007D), // {}
        (0x00AB, 0x00BB), // «»
    ]

    /// Decided for the file, not the line: a correct file also opens a line with "...".
    static func detect(in cues: [SubtitleCue]) -> Bool {
        var starts = 0, ends = 0
        for cue in cues.prefix(300) {
            for rawLine in (cue.text ?? "").split(whereSeparator: \.isNewline) {
                let line = strippingLeadingOverrideTags(rawLine)
                guard isRightToLeft(line) else { continue }
                let trimmedStart = line.drop(while: { $0 == " " || $0 == "\u{0640}" })
                if let first = trimmedStart.first,
                   sentencePunctuation.contains(first),
                   !(first == "." && trimmedStart.dropFirst().first == ".") {
                    starts += 1
                }
                if let last = line.last(where: { $0 != " " && $0 != "\u{0640}" }),
                   sentencePunctuation.contains(last) {
                    ends += 1
                }
            }
        }
        return starts >= 3 && starts > ends * 3
    }

    /// Swaps the punctuation at the two ends of every Hebrew or Arabic line. Each group
    /// goes back to front with its brackets and guillemets mirrored, keeping leading `{\...}`
    /// override tags anchored and preserving character styling.
    static func unflip(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
            guard let line else { return }
            let tagLen = leadingOverrideTagLength(in: line as NSString)
            let bodyStart = range.location + tagLen
            let bodyLength = range.length - tagLen
            guard bodyLength > 0 else { return }
            let body = (line as NSString).substring(from: tagLen)
            guard isRightToLeft(body) else { return }
            let units = Array(body.utf16)
            let lead = units.prefix { edgePunctuation.contains($0) }.count
            let trail = units.dropFirst(lead).reversed().prefix { edgePunctuation.contains($0) }.count
            let leading = NSRange(location: bodyStart, length: lead)
            let trailing = NSRange(location: bodyStart + bodyLength - trail, length: trail)
            let start = reversed(text.attributedSubstring(from: trailing))
            let end = reversed(text.attributedSubstring(from: leading))
            // The end first, so the range at the start is still where it was.
            text.replaceCharacters(in: trailing, with: end)
            text.replaceCharacters(in: leading, with: start)
        }
    }

    /// Repairs reversed bracket/guillemet pairs (e.g. `»مرحبا«` → `«مرحبا»`) and
    /// Arabic presentation forms on strong RTL lines while keeping styling intact.
    static func repairRtlArtifacts(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
            guard let line else { return }
            let tagLen = leadingOverrideTagLength(in: line as NSString)
            let bodyStart = range.location + tagLen
            let bodyLength = range.length - tagLen
            guard bodyLength > 0 else { return }
            let body = (line as NSString).substring(from: tagLen)
            guard isRightToLeft(body) else { return }

            let units = Array(body.utf16)
            for pair in bracketPairs where isReversedBracketPair(units, open: pair.open, close: pair.close) {
                for offset in 0..<units.count {
                    let u = units[offset]
                    if u == pair.open || u == pair.close {
                        let replacement = u == pair.open
                            ? String(UnicodeScalar(pair.close)!)
                            : String(UnicodeScalar(pair.open)!)
                        text.replaceCharacters(in: NSRange(location: bodyStart + offset, length: 1), with: replacement)
                    }
                }
            }

            if containsArabicPresentationForm(body) {
                normalizePresentationForms(in: text, range: NSRange(location: bodyStart, length: bodyLength))
            }
        }
    }

    static func isReversedBracketPair(_ units: [unichar], open: unichar, close: unichar) -> Bool {
        var openCount = 0
        var closeCount = 0
        var normalDepth = 0
        var normalWentNegative = false
        var swappedDepth = 0
        for u in units {
            if u == open {
                openCount += 1
                normalDepth += 1
                swappedDepth -= 1
                if swappedDepth < 0 { return false }
            } else if u == close {
                closeCount += 1
                normalDepth -= 1
                if normalDepth < 0 { normalWentNegative = true }
                swappedDepth += 1
            }
        }
        return openCount > 0 && openCount == closeCount && normalWentNegative && swappedDepth == 0
    }

    private static func leadingOverrideTagLength(in line: NSString) -> Int {
        var i = 0
        let length = line.length
        while i + 2 < length, line.character(at: i) == 0x007B, line.character(at: i + 1) == 0x005C { // {\
            var close = i + 2
            while close < length {
                let c = line.character(at: close)
                if c == 0x007D { break } // }
                if c == 0x007B || c == 0x000A || c == 0x000D { return i }
                close += 1
            }
            if close >= length || line.character(at: close) != 0x007D { return i }
            i = close + 1
        }
        return i
    }

    private static func strippingLeadingOverrideTags<S: StringProtocol>(_ line: S) -> Substring {
        let s = String(line)
        let len = leadingOverrideTagLength(in: s as NSString)
        guard len > 0 else { return Substring(s) }
        let idx = String.Index(utf16Offset: len, in: s)
        return s[idx...]
    }

    private static func containsArabicPresentationForm(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            (0xFB50...0xFDFF).contains(scalar.value) || (0xFE70...0xFEFF).contains(scalar.value)
        }
    }

    private static func normalizePresentationForms(in text: NSMutableAttributedString, range: NSRange) {
        let substring = (text.string as NSString).substring(with: range)
        let scalars = Array(substring.unicodeScalars)
        var utf16Offset = 0
        for scalar in scalars {
            let scalarLen = scalar.utf16.count
            if (0xFB50...0xFDFF).contains(scalar.value) || (0xFE70...0xFEFF).contains(scalar.value) {
                let normalized = String(scalar).precomposedStringWithCompatibilityMapping
                if normalized != String(scalar), normalized.utf16.count == scalarLen {
                    text.replaceCharacters(
                        in: NSRange(location: range.location + utf16Offset, length: scalarLen),
                        with: normalized
                    )
                }
            }
            utf16Offset += scalarLen
        }
    }

    private static func reversed(_ group: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for index in (0..<group.length).reversed() {
            let character = group.attributedSubstring(from: NSRange(location: index, length: 1))
            result.append(character)
            if let mirror = mirrored[character.string] {
                result.replaceCharacters(in: NSRange(location: result.length - 1, length: 1), with: mirror)
            }
        }
        return result
    }

    private static func isRightToLeft(_ line: some StringProtocol) -> Bool {
        line.unicodeScalars.contains {
            (0x0590...0x06FF).contains($0.value) ||
            (0x0750...0x077F).contains($0.value) ||
            (0x08A0...0x08FF).contains($0.value) ||
            (0xFB50...0xFDFF).contains($0.value) ||
            (0xFE70...0xFEFF).contains($0.value)
        }
    }
}

/// A subtitle line with a real outline: the glyph outlines stroked with round
/// joins, the text filled on top. Replaces eight stacked offset shadows, which
/// compounded into a stepped, uneven outline on curves and diacritics.
struct OutlinedSubtitleText: UIViewRepresentable {
    let text: NSAttributedString
    let outline: NSAttributedString?
    let outlineWidth: CGFloat

    init(_ text: NSAttributedString, appearance: SubtitleTextAppearance) {
        self.text = text
        self.outline = SubtitleAttributedText.outline(of: text, appearance: appearance)
        self.outlineWidth = appearance.outlineWidth
    }

    func makeUIView(context: Context) -> OutlinedSubtitleLabel {
        let view = OutlinedSubtitleLabel()
        view.configure(text: text, outline: outline, outlineWidth: outlineWidth)
        return view
    }

    func updateUIView(_ view: OutlinedSubtitleLabel, context: Context) {
        view.configure(text: text, outline: outline, outlineWidth: outlineWidth)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: OutlinedSubtitleLabel, context: Context) -> CGSize? {
        uiView.fittingSize(maxWidth: proposal.width)
    }
}

final class OutlinedSubtitleLabel: UIView {
    private var text = NSAttributedString()
    private var outline: NSAttributedString?
    private var outlineWidth: CGFloat = 0
    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    /// Room around the text for the outline (and antialiasing).
    var padding: CGFloat { outline == nil ? 1 : ceil(outlineWidth) + 1 }

    func configure(text: NSAttributedString, outline: NSAttributedString?, outlineWidth: CGFloat) {
        guard !text.isEqual(to: self.text) || outline != self.outline || outlineWidth != self.outlineWidth else { return }
        self.text = text
        self.outline = outline
        self.outlineWidth = outlineWidth
        invalidateIntrinsicContentSize()
        setNeedsDisplay()
    }

    func fittingSize(maxWidth: CGFloat?) -> CGSize {
        Self.fittingSize(of: text, padding: padding, maxWidth: maxWidth)
    }

    static func fittingSize(of text: NSAttributedString, padding: CGFloat, maxWidth: CGFloat?) -> CGSize {
        let available = maxWidth.map { max(1, $0 - padding * 2) } ?? 100_000
        let used = text.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: options,
            context: nil
        )
        return CGSize(width: ceil(used.width) + padding * 2, height: ceil(used.height) + padding * 2)
    }

    override func draw(_ rect: CGRect) {
        let textRect = bounds.insetBy(dx: padding, dy: padding)
        if let outline, let context = UIGraphicsGetCurrentContext() {
            context.saveGState()
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.setLineWidth(outlineWidth * 2)
            context.setTextDrawingMode(.stroke)
            outline.draw(with: textRect, options: Self.options, context: nil)
            context.restoreGState()
        }
        text.draw(with: textRect, options: Self.options, context: nil)
    }
}
