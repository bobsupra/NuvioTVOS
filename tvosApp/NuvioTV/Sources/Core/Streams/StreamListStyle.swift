import CoreGraphics
import Foundation

/// How the list of sources looks when an episode or a film is opened (Settings → Playback →
/// Stream List, an editor with a live preview): the size of the text, of the details under the
/// name, of the badges and the add-on logo, the cards and the space in them, how wide and how
/// tall the list is, and how much of a stream's name and description shows before it is cut.
/// The defaults are the list as it was.
struct StreamListStyle: Equatable {
    enum CardSize: String, CaseIterable {
        case compact
        case standard = "default"
        case large

        var label: String {
            switch self {
            case .compact: return "Compact"
            case .standard: return "Default"
            case .large: return "Large"
            }
        }
    }

    enum Width: String, CaseIterable {
        case standard = "default"
        case wide
        case full

        var label: String {
            switch self {
            case .standard: return "Default"
            case .wide: return "Wide"
            case .full: return "Full"
            }
        }
    }

    enum Height: String, CaseIterable {
        case standard = "default"
        case tall
        case full

        var label: String {
            switch self {
            case .standard: return "Default"
            case .tall: return "Tall"
            case .full: return "Full"
            }
        }
    }

    /// Smaller, as it is, or larger: the details, the badges, the add-on logo.
    enum Step: String, CaseIterable {
        case small
        case standard = "default"
        case large

        var label: String {
            switch self {
            case .small: return "Small"
            case .standard: return "Default"
            case .large: return "Large"
            }
        }
    }

    enum Spacing: String, CaseIterable {
        case tight
        case standard = "default"
        case loose

        var label: String {
            switch self {
            case .tight: return "Tight"
            case .standard: return "Default"
            case .loose: return "Loose"
            }
        }

        var factor: CGFloat {
            switch self {
            case .tight: return 0.5
            case .standard: return 1
            case .loose: return 1.6
            }
        }
    }

    enum TitleSize: String, CaseIterable {
        case matchDetails = "details"
        case small
        case standard = "default"
        case large

        var label: String {
            switch self {
            case .matchDetails: return "Match Details"
            case .small: return "Small"
            case .standard: return "Default"
            case .large: return "Large"
            }
        }
    }

    enum TitleWeight: String, CaseIterable {
        case regular
        case medium
        case semibold
        case standard = "default"

        var label: String {
            switch self {
            case .regular: return "Regular"
            case .medium: return "Medium"
            case .semibold: return "Semibold"
            case .standard: return "Default"
            }
        }
    }

    /// Spacing of the cards and around them, in points.
    struct Metrics: Equatable {
        var horizontalPadding: CGFloat
        var verticalPadding: CGFloat
        var minHeight: CGFloat
        var cardSpacing: CGFloat
        var lineSpacing: CGFloat
        var panelPadding: CGFloat
        var logoSize: CGFloat
    }

    /// Where the summary (logo, episode) and the list go on the screen.
    struct Layout: Equatable {
        var summaryWidth: CGFloat
        var panelWidth: CGFloat
        var panelHeight: CGFloat
        /// The filters, the episode line when shown, and the list.
        var stackHeight: CGFloat
        var stackSpacing: CGFloat
        var showsSummary: Bool
        var showsHeader: Bool
    }

    static let textScales = [50, 60, 70, 80, 90, 100, 115, 130, 150]
    static let nameLineChoices = [2, 0]
    static let descriptionLineChoices = [3, 6, 10, 0]
    static let filterRowHeight: CGFloat = 90
    static let headerHeight: CGFloat = 112

    /// Text size in percent of the default.
    var textScale: Int = 100
    /// The description (file name and details) against the name.
    var detailSize: Step = .standard
    var titleSize: TitleSize = .standard
    var titleWeight: TitleWeight = .standard
    var badgeSize: Step = .standard
    /// The space between two badges on a card.
    var badgeSpacing: Spacing = .standard
    var logoSize: Step = .standard
    var cardSize: CardSize = .standard
    var spacing: Spacing = .standard
    var width: Width = .standard
    var height: Height = .standard
    /// Lines of the name and of the description before they are cut; nil shows all.
    var nameLines: Int? = 2
    var descriptionLines: Int? = 6
    /// With the full width, the logo and the episode go above the list.
    var episodeHeader = true
    /// The focused card shows its whole name and description.
    var expandFocused = false
    /// Remove file-size fragments from the displayed name and description.
    var hideFileSize = false
    /// Remove add-on names from displayed stream names and cards.
    var hideAddonName = false
    /// Remove the stream title from stream cards when details or badges exist.
    var hideTitle = false
    /// Remove file names and description details from stream cards.
    var hideDescription = false
    /// Draw SF Symbols in place of the emoji add-ons use as line markers.
    var symbolIcons = false

    init() {}

    init(
        textScale: Int,
        cardSize: String,
        width: String,
        nameLines: Int,
        descriptionLines: Int,
        episodeHeader: Bool,
        expandFocused: Bool,
        hideFileSize: Bool = false,
        hideAddonName: Bool = false,
        hideTitle: Bool = false,
        hideDescription: Bool = false,
        symbolIcons: Bool = false,
        titleSize: String = TitleSize.standard.rawValue,
        titleWeight: String = TitleWeight.standard.rawValue,
        detailSize: String = Step.standard.rawValue,
        badgeSize: String = Step.standard.rawValue,
        logoSize: String = Step.standard.rawValue,
        spacing: String = Spacing.standard.rawValue,
        height: String = Height.standard.rawValue,
        badgeSpacing: String = Spacing.standard.rawValue
    ) {
        self.textScale = Self.textScales.contains(textScale) ? textScale : 100
        self.cardSize = CardSize(rawValue: cardSize) ?? .standard
        self.width = Width(rawValue: width) ?? .standard
        self.nameLines = nameLines > 0 ? nameLines : nil
        self.descriptionLines = descriptionLines > 0 ? descriptionLines : nil
        self.episodeHeader = episodeHeader
        self.expandFocused = expandFocused
        self.hideFileSize = hideFileSize
        self.hideAddonName = hideAddonName
        self.hideTitle = hideTitle
        self.hideDescription = hideDescription
        self.symbolIcons = symbolIcons
        self.titleSize = TitleSize(rawValue: titleSize) ?? .standard
        self.titleWeight = TitleWeight(rawValue: titleWeight) ?? .standard
        self.detailSize = Step(rawValue: detailSize) ?? .standard
        self.badgeSize = Step(rawValue: badgeSize) ?? .standard
        self.logoSize = Step(rawValue: logoSize) ?? .standard
        self.spacing = Spacing(rawValue: spacing) ?? .standard
        self.height = Height(rawValue: height) ?? .standard
        self.badgeSpacing = Spacing(rawValue: badgeSpacing) ?? .standard
    }

    static func current(in settings: UserDefaults = ProfileSettings.current) -> StreamListStyle {
        func int(_ key: String, _ fallback: Int) -> Int {
            settings.object(forKey: key) == nil ? fallback : settings.integer(forKey: key)
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            settings.object(forKey: key) == nil ? fallback : settings.bool(forKey: key)
        }
        func string(_ key: String) -> String {
            settings.string(forKey: key) ?? "default"
        }
        return StreamListStyle(
            textScale: int(SettingsKey.streamListTextScale, 100),
            cardSize: string(SettingsKey.streamListCardSize),
            width: string(SettingsKey.streamListWidth),
            nameLines: int(SettingsKey.streamListNameLines, 2),
            descriptionLines: int(SettingsKey.streamListDescriptionLines, 6),
            episodeHeader: bool(SettingsKey.streamListEpisodeHeader, true),
            expandFocused: bool(SettingsKey.streamListExpandFocused, false),
            hideFileSize: bool(SettingsKey.streamListHideFileSize, false),
            hideAddonName: bool(SettingsKey.streamListHideAddonName, false),
            hideTitle: bool(SettingsKey.streamListHideTitle, false),
            hideDescription: bool(SettingsKey.streamListHideDescription, false),
            symbolIcons: bool(SettingsKey.streamListSymbolIcons, false),
            titleSize: string(SettingsKey.streamListTitleSize),
            titleWeight: string(SettingsKey.streamListTitleWeight),
            detailSize: string(SettingsKey.streamListDetailSize),
            badgeSize: string(SettingsKey.streamListBadgeSize),
            logoSize: string(SettingsKey.streamListLogoSize),
            spacing: string(SettingsKey.streamListSpacing),
            height: string(SettingsKey.streamListHeight),
            badgeSpacing: string(SettingsKey.streamListBadgeSpacing))
    }

    /// Display-only cleanup; the underlying stream remains available unchanged for sorting,
    /// playback, and badge matching. Returning the input directly when disabled preserves the
    /// existing display exactly.
    static func displayText(_ text: String, hidingFileSize: Bool) -> String {
        guard hidingFileSize else { return text }
        let fullRange = NSRange(text.startIndex..., in: text)
        guard fileSizePattern.firstMatch(in: text, range: fullRange) != nil else { return text }

        let normalizedText = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedText.components(separatedBy: "\n").compactMap { line -> String? in
            let range = NSRange(line.startIndex..., in: line)
            guard fileSizePattern.firstMatch(in: line, range: range) != nil else { return line }

            var cleaned = fileSizePattern.stringByReplacingMatches(
                in: line,
                range: range,
                withTemplate: ""
            )
            cleaned = cleaned.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            cleaned = repeatedSeparatorPattern.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(cleaned.startIndex..., in: cleaned),
                withTemplate: " $1 "
            )
            cleaned = cleaned.replacingOccurrences(
                of: #"[ \t]+([,;:])"#,
                with: "$1",
                options: .regularExpression
            )
            cleaned = cleaned.trimmingCharacters(
                in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "|•·/,:;–—-"))
            )
            return cleaned.isEmpty ? nil : cleaned
        }
        return lines.joined(separator: "\n")
    }

    /// Strips the add-on name from the displayed text (such as `"Torrentio\n1080p"` -> `"1080p"`).
    static func displayText(_ text: String, hidingAddonName addonName: String) -> String {
        let trimmedAddon = addonName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddon.isEmpty else { return text }
        let lines = text.components(separatedBy: .newlines)
        let cleanedLines = lines.compactMap { line -> String? in
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine.caseInsensitiveCompare(trimmedAddon) == .orderedSame ||
               trimmedLine.caseInsensitiveCompare("[\(trimmedAddon)]") == .orderedSame {
                return nil
            }
            let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: trimmedAddon) + #"\b"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(line.startIndex..., in: line)
                var result = regex.stringByReplacingMatches(in: line, range: range, withTemplate: "")
                result = result.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                result = repeatedSeparatorPattern.stringByReplacingMatches(
                    in: result,
                    range: NSRange(result.startIndex..., in: result),
                    withTemplate: " $1 "
                )
                result = result.trimmingCharacters(
                    in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "|•·/,:;–—-"))
                )
                return result.isEmpty ? nil : result
            }
            return trimmedLine
        }
        return cleanedLines.joined(separator: "\n")
    }

    private static let fileSizePattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])(?:(?:💾|💽|📦)[ \t]*[:=]?[ \t]*)?(?:(?:file[ \t_-]*size|size)[ \t]*[:=]?[ \t]*)?\d+(?:[.,]\d+)?[ \t]*(?:[KMGT](?:I?B))(?![\p{L}\p{N}])(?![ \t]*/[ \t]*s(?:ec(?:ond)?s?)?\b)"#,
        options: [.caseInsensitive]
    )

    private static let repeatedSeparatorPattern = try! NSRegularExpression(
        pattern: #"\s*([|•·/,:;–—-])(?:\s*[|•·/,:;–—-])+\s*"#
    )

    // MARK: Sizes

    private var scale: CGFloat { CGFloat(textScale) / 100 }

    private static func factor(_ step: Step, small: CGFloat, large: CGFloat) -> CGFloat {
        switch step {
        case .small: return small
        case .standard: return 1
        case .large: return large
        }
    }

    private static let invisibleTitleCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}"))

    struct ResolvedCardText: Equatable {
        let primaryName: String?
        let secondaryName: String?
        let descriptionText: String?
    }

    /// `name` is drawn in place of the stream's own name when given.
    static func nameLines(
        for stream: NuvioStream,
        name: String? = nil,
        hidingFileSize: Bool = false,
        hidingAddonName: Bool = false
    ) -> [String] {
        var displayedName = Self.displayText(name ?? stream.name ?? "", hidingFileSize: hidingFileSize)
        if hidingAddonName, let addon = stream.addonName, !addon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            displayedName = Self.displayText(displayedName, hidingAddonName: addon)
        }
        let raw = displayedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw
            .components(separatedBy: .newlines)
            .compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.trimmingCharacters(in: Self.invisibleTitleCharacters).isEmpty ? nil : trimmed
            }
    }

    /// `name` and `description` are drawn in place of the stream's own when
    /// given (Settings → Connected Services → Formatting).
    func resolvedCardText(
        for stream: NuvioStream,
        name: String? = nil,
        description: String? = nil,
        hasOtherContent: Bool = false
    ) -> ResolvedCardText {
        let descriptionText: String?
        if hideDescription {
            descriptionText = nil
        } else {
            let formatted = (description ?? stream.description).map {
                Self.displayText($0, hidingFileSize: hideFileSize)
            }
            if let formatted, !formatted.trimmingCharacters(in: Self.invisibleTitleCharacters).isEmpty {
                descriptionText = formatted
            } else {
                descriptionText = nil
            }
        }

        let lines = hideTitle
            ? []
            : Self.nameLines(
                for: stream,
                name: name,
                hidingFileSize: hideFileSize,
                hidingAddonName: hideAddonName
            )
        let primaryName: String?
        if let first = lines.first {
            primaryName = first
        } else if descriptionText == nil && !hasOtherContent {
            primaryName = "Stream"
        } else {
            primaryName = nil
        }
        let rest = lines.dropFirst().joined(separator: " ")
        return ResolvedCardText(
            primaryName: primaryName,
            secondaryName: rest.isEmpty ? nil : rest,
            descriptionText: descriptionText
        )
    }

    /// A text size of the list at this style's scale.
    func font(_ size: CGFloat) -> CGFloat {
        (size * scale).rounded()
    }

    /// The description's text size (it follows the text size, and its own step).
    func detailFont(_ size: CGFloat) -> CGFloat {
        (size * scale * Self.factor(detailSize, small: 0.85, large: 1.15)).rounded()
    }

    /// The stream title's first-line font size.
    var primaryTitleFontSize: CGFloat {
        titleFontSize(base: 34)
    }

    /// The stream title's remaining-lines font size.
    var secondaryTitleFontSize: CGFloat {
        titleFontSize(base: 38)
    }

    private func titleFontSize(base: CGFloat) -> CGFloat {
        switch titleSize {
        case .matchDetails:
            return detailFont(26)
        case .small:
            return (base * scale * 0.85).rounded()
        case .standard:
            return font(base)
        case .large:
            return (base * scale * 1.15).rounded()
        }
    }

    /// How much larger than at the default the badges are drawn.
    var badgeScale: CGFloat {
        scale * Self.factor(badgeSize, small: 0.8, large: 1.25)
    }

    /// The space between badges against the default (Settings › Manage Badges).
    var badgeGapFactor: CGFloat {
        switch badgeSpacing {
        case .tight: return 0.25
        case .standard: return 1
        case .loose: return 1.8
        }
    }

    /// The description's space between lines.
    var detailLineSpacing: CGFloat {
        5 * spacing.factor
    }

    var metrics: Metrics {
        var metrics: Metrics
        switch cardSize {
        case .compact:
            metrics = Metrics(horizontalPadding: 24, verticalPadding: 18, minHeight: 0,
                              cardSpacing: 14, lineSpacing: 8, panelPadding: 28, logoSize: 72)
        case .standard:
            metrics = Metrics(horizontalPadding: 36, verticalPadding: 34, minHeight: 250,
                              cardSpacing: 28, lineSpacing: 14, panelPadding: 40, logoSize: 96)
        case .large:
            metrics = Metrics(horizontalPadding: 44, verticalPadding: 40, minHeight: 290,
                              cardSpacing: 32, lineSpacing: 16, panelPadding: 44, logoSize: 96)
        }
        metrics.lineSpacing = (metrics.lineSpacing * spacing.factor).rounded()
        metrics.logoSize = (metrics.logoSize * Self.factor(logoSize, small: 0.7, large: 1.35)).rounded()
        return metrics
    }

    /// The summary on the left and the list on the right of a `width` × `height` screen. The
    /// default is the list as it was; wide narrows the summary; full leaves it out, and the
    /// episode then goes above the list when `episodeHeader` is on. Tall and full heights use
    /// more of the screen's height.
    func layout(width canvasWidth: CGFloat, height canvasHeight: CGFloat) -> Layout {
        let standardSummary = min(canvasWidth * 0.34, 620)
        let showsHeader = width == .full && episodeHeader
        let stackSpacing: CGFloat = showsHeader ? 20 : 28
        let above = showsHeader
            ? Self.filterRowHeight + Self.headerHeight + 2 * stackSpacing
            : Self.filterRowHeight + stackSpacing
        // The most the list can take: the screen less 44 above and below, and what is above it.
        let room = max(canvasHeight - 88 - above, 360)
        let panelHeight: CGFloat
        switch height {
        case .standard: panelHeight = min(min(max(canvasHeight - 300, 440), 720), room)
        case .tall: panelHeight = min(820, room)
        case .full: panelHeight = room
        }
        let stackHeight = panelHeight + above

        switch width {
        case .standard:
            return Layout(
                summaryWidth: standardSummary, panelWidth: min(canvasWidth * 0.56, 1_080),
                panelHeight: panelHeight, stackHeight: stackHeight, stackSpacing: stackSpacing,
                showsSummary: true, showsHeader: false)
        case .wide:
            let panelWidth = min(canvasWidth * 0.70, 1_344)
            // The rest, less the margins (96 left, 64 right) and a gap of 40.
            let summaryWidth = max(min(standardSummary, canvasWidth - panelWidth - 200), 0)
            return Layout(
                summaryWidth: summaryWidth, panelWidth: panelWidth,
                panelHeight: panelHeight, stackHeight: stackHeight, stackSpacing: stackSpacing,
                showsSummary: summaryWidth >= 240, showsHeader: false)
        case .full:
            return Layout(
                summaryWidth: 0, panelWidth: max(canvasWidth - 128, 0),
                panelHeight: panelHeight, stackHeight: stackHeight, stackSpacing: stackSpacing,
                showsSummary: false, showsHeader: showsHeader)
        }
    }

    // MARK: Settings

    static func textScaleLabel(_ percent: Int) -> String { "\(percent) %" }

    static func textScale(fromLabel label: String) -> Int {
        Int(label.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) ?? 100
    }

    static func linesLabel(_ lines: Int) -> String { lines > 0 ? "\(lines)" : "All" }

    static func lines(fromLabel label: String) -> Int { Int(label) ?? 0 }

    /// One line for the Stream List entry in Settings.
    var summary: String {
        var parts = ["Text \(Self.textScaleLabel(textScale))", "\(cardSize.label) cards", "\(width.label) width"]
        if height != .standard { parts.append("\(height.label) height") }
        return parts.joined(separator: " · ")
    }

    var localizedSummary: String {
        var parts = [
            L10n.format("tvos_settings_stream_list_summary_text", fallback: "Text %@", Self.textScaleLabel(textScale)),
            L10n.format("tvos_settings_stream_list_summary_cards", fallback: "%@ cards", L10n.optionLabel(cardSize.label)),
            L10n.format("tvos_settings_stream_list_summary_width", fallback: "%@ width", L10n.optionLabel(width.label))
        ]
        if height != .standard {
            parts.append(L10n.format("tvos_settings_stream_list_summary_height", fallback: "%@ height", L10n.optionLabel(height.label)))
        }
        return parts.joined(separator: " · ")
    }
}
