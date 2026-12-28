import SwiftUI
#if canImport(AetherEngine)
import AetherEngine
#endif
import AetherEngine

enum PlayerSubtitleLayoutMetrics {
    // Adds a little more clearance above the controls than the InSight tab gap.
    static let controlsVisibleLiftPoints: CGFloat = 272

    /// Whether a placed text line moves up with the bottom lines while the controls show:
    /// only one aligned to the bottom (`\an1`–`\an3`, or none) without a `\pos` anchor.
    static func liftsWithBottomLines(_ placement: SubtitleTextPlacement) -> Bool {
        guard placement.position == nil else { return false }
        let alignment = (1...9).contains(placement.alignment ?? 2) ? (placement.alignment ?? 2) : 2
        return alignment <= 3
    }

    /// Whether a picture subtitle (its normalized rect, y from the top) moves up with the
    /// bottom lines: one centred in the lower half of the picture.
    static func liftsWithBottomLines(_ imageRect: CGRect) -> Bool {
        imageRect.midY >= 0.5
    }
}

/// Host-rendered subtitle layer for Aether sessions.
/// Placed above the video surface and below transport controls.
struct PlayerSubtitleOverlay: View {
    @ObservedObject var playback: AetherSubtitleOverlayState
    @ObservedObject var translation: AISubtitleTranslationState
    let subtitleDelaySeconds: Double
    let videoNaturalSize: CGSize
    let aspectMode: PlayerAspectMode
    let style: SubtitleStyle
    var secondaryPosition: DualSubtitlePosition = .auto
    let controlsVisible: Bool
    /// Settings → Subtitles → Strip SDH Subtitles.
    private let stripsSDH = ProfileSettings.current.object(forKey: SettingsKey.subtitleStripSDH) as? Bool ?? false

    private var textSize: CGFloat {
        min(max(CGFloat(style.textSize) / 100 * 55, 2), 125)
    }
    private var secondaryTextSize: CGFloat {
        max(2, textSize * 0.92)
    }
    private var outlineWidth: CGFloat {
        guard style.outlineEnabled else { return 0 }
        let configured = CGFloat(min(max(style.outlineWidth, 1), 8))
        return min(configured, max(0.5, textSize * 0.3))
    }
    private var isTopAligned: Bool { style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame }
    private var controlsVisibleOffset: CGFloat {
        controlsVisible && !isTopAligned ? -PlayerSubtitleLayoutMetrics.controlsVisibleLiftPoints : 0
    }
    /// A placed line lifts with the bottom ones only when it sits at the bottom by its `\an`;
    /// a line at the top or in the middle, or placed with `\pos` (a sign), stays, as libass does.
    private func liftOffset(for placement: SubtitleTextPlacement) -> CGFloat {
        PlayerSubtitleLayoutMetrics.liftsWithBottomLines(placement) ? controlsVisibleOffset : 0
    }
    /// A picture subtitle lifts when it is in the lower half of the picture.
    private func liftOffset(for image: SubtitleImage) -> CGFloat {
        PlayerSubtitleLayoutMetrics.liftsWithBottomLines(image.position) ? controlsVisibleOffset : 0
    }
    private var verticalOffset: CGFloat { CGFloat(style.subMarginY) }
    private var horizontalMargin: CGFloat { CGFloat(min(max(style.horizontalMargin, 0), 200)) }

    private func textAppearance(alignment: TextAlignment, scale: CGFloat = 1.0) -> SubtitleTextAppearance {
        let scaledSize = max(2, textSize * scale)
        let scaledOutline = outlineWidth > 0 ? min(outlineWidth, max(0.5, scaledSize * 0.3)) : 0
        return subtitleTextAppearance(style: style, textSize: scaledSize, outlineWidth: scaledOutline, alignment: alignment)
    }

    private var primaryEvaluationTime: Double {
        playback.primaryAppliesDelay ? playback.sourceTime - subtitleDelaySeconds : playback.sourceTime
    }

    private var secondaryEvaluationTime: Double {
        playback.secondaryAppliesDelay ? playback.sourceTime - subtitleDelaySeconds : playback.sourceTime
    }

    /// None while libass draws the channel (`drawsPrimaryCues`): its cues are the ASS events.
    private var activeCues: [SubtitleCue] {
        guard playback.drawsPrimaryCues else { return [] }
        let time = primaryEvaluationTime
        return playback.cues.filter { cue in
            time >= cue.startTime && time <= cue.endTime
        }
    }

    private var secondaryActiveCues: [SubtitleCue] {
        guard playback.drawsSecondaryCues else { return [] }
        let time = secondaryEvaluationTime
        return playback.secondaryCues.filter { cue in
            time >= cue.startTime && time <= cue.endTime
        }
    }

    private var activeTextCues: [SubtitleCue] {
        activeCues.filter {
            if case .image = $0.body { return false }
            return $0.placement == nil
        }
    }

    private var placedTextCues: [SubtitleCue] {
        activeCues.filter {
            if case .image = $0.body { return false }
            return $0.placement != nil
        }
    }

    private var activeBitmapCues: [SubtitleCue] {
        activeCues.filter {
            if case .image = $0.body { return true }
            return false
        }
    }

    private var secondaryActiveTextCues: [SubtitleCue] {
        secondaryActiveCues.filter {
            if case .image = $0.body { return false }
            return $0.placement == nil
        }
    }

    private var secondaryPlacedTextCues: [SubtitleCue] {
        secondaryActiveCues.filter {
            if case .image = $0.body { return false }
            return $0.placement != nil
        }
    }

    private var secondaryActiveBitmapCues: [SubtitleCue] {
        secondaryActiveCues.filter {
            if case .image = $0.body { return true }
            return false
        }
    }

    /// The file stores its right-to-left punctuation on the wrong side (`PreFlippedSubtitles`).
    private var cuesArePreFlipped: Bool { PreFlippedSubtitles.detect(in: playback.cues) }
    private var secondaryCuesArePreFlipped: Bool { PreFlippedSubtitles.detect(in: playback.secondaryCues) }

    var body: some View {
        GeometryReader { geo in
            let videoRect = playback.nativeVideoRect ?? displayedVideoRect(
                container: geo.size,
                video: videoNaturalSize,
                mode: aspectMode
            )
            let primaryHasPlainBottomText = !playback.isASSActive && !activeTextCues.isEmpty
            let resolvedSecondary = secondaryPosition.resolvedPlacement(
                primaryHasPlainBottomText: primaryHasPlainBottomText,
                primaryIsTopAligned: isTopAligned
            )
            let shouldRenderSecondaryPlainText = playback.secondaryASSRenderer == nil
            let secondaryPlainTextIsTop = resolvedSecondary == .top

            ZStack {
                // Lines at the bottom lift over the player controls; lines at the top stay, or
                // they would go off the picture (`liftOffset`, and libass's line position).
                ZStack {
                    ForEach(activeBitmapCues) { cue in
                        if case .image(let image) = cue.body {
                            bitmapCue(image, videoRect: videoRect)
                                .offset(y: liftOffset(for: image))
                        }
                    }

                    ForEach(secondaryActiveBitmapCues) { cue in
                        if case .image(let image) = cue.body {
                            bitmapCue(image, videoRect: videoRect)
                                .offset(y: liftOffset(for: image))
                        }
                    }

                    if let renderer = playback.assRenderer {
                        ASSRenderedSubtitles(
                            renderer: renderer,
                            reloadSignal: playback.assReloadSignal,
                            onCanvasSizeChanged: playback.onASSCanvasSizeChanged,
                            presentationDrive: playback.assPresentationDrive,
                            bottomLift: -controlsVisibleOffset,
                            onBottomLiftChanged: playback.onASSBottomLiftChanged
                        )
                        .id(ObjectIdentifier(renderer))
                        .frame(width: videoRect.width, height: videoRect.height)
                        .position(x: videoRect.midX, y: videoRect.midY)
                    } else if playback.isASSActive {
                        VStack(spacing: 10) {
                            ForEach(activeTextCues) { cue in
                                if let raw = cue.text,
                                   let plain = ASSPlainTextFallback.text(from: raw),
                                   let shown = stripsSDH ? SubtitleSDHFilter.stripped(plain) : plain {
                                    outlinedText(shown, alignment: .center)
                                }
                            }
                        }
                        .frame(
                            width: max(videoRect.width - horizontalMargin * 2, 1),
                            height: max(geo.size.height - verticalOffset, 1),
                            alignment: isTopAligned ? .top : .bottom
                        )
                        .position(
                            x: videoRect.midX,
                            y: isTopAligned
                                ? verticalOffset + max(geo.size.height - verticalOffset, 1) / 2
                                : max(geo.size.height - verticalOffset, 1) / 2
                        )
                        .offset(y: controlsVisibleOffset)
                    } else {
                        ForEach(placedTextCues) { cue in
                            if let placement = cue.placement {
                                SubtitleCuePlacementLayout(
                                    placement: placement,
                                    horizontalMargin: horizontalMargin,
                                    verticalMargin: verticalOffset
                                ) {
                                    textBody(cue, alignment: textAlignment(for: placement))
                                }
                                .frame(width: videoRect.width, height: videoRect.height)
                                .position(x: videoRect.midX, y: videoRect.midY)
                                .offset(y: liftOffset(for: placement))
                            }
                        }

                        // Multiple simultaneous dialogue cues stack above the video
                        // bottom instead of being painted on the same baseline.
                        VStack(spacing: 10) {
                            if shouldRenderSecondaryPlainText,
                               resolvedSecondary == .stackedAbovePrimary,
                               !secondaryActiveTextCues.isEmpty {
                                secondaryPlainTextStack(cues: secondaryActiveTextCues, scale: 0.92)
                            }

                            ForEach(activeTextCues) { cue in
                                textBody(cue)
                            }
                            if translation.isTranslating(cueIDs: (activeTextCues + placedTextCues).map(\.id)) {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles")
                                    Text("AI")
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white.opacity(0.72))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.36), in: Capsule())
                            }
                        }
                        .frame(
                            width: max(videoRect.width - horizontalMargin * 2, 1),
                            height: max(geo.size.height - verticalOffset, 1),
                            alignment: isTopAligned ? .top : .bottom
                        )
                        .position(
                            x: videoRect.midX,
                            y: isTopAligned
                                ? verticalOffset + max(geo.size.height - verticalOffset, 1) / 2
                                : max(geo.size.height - verticalOffset, 1) / 2
                        )
                        .offset(y: controlsVisibleOffset)
                    }

                    if let secondaryRenderer = playback.secondaryASSRenderer {
                        ASSRenderedSubtitles(
                            renderer: secondaryRenderer,
                            reloadSignal: playback.secondaryASSReloadSignal,
                            onCanvasSizeChanged: playback.onSecondaryASSCanvasSizeChanged,
                            presentationDrive: playback.secondaryASSPresentationDrive,
                            bottomLift: -controlsVisibleOffset,
                            onBottomLiftChanged: playback.onSecondaryASSBottomLiftChanged
                        )
                        .id(ObjectIdentifier(secondaryRenderer))
                        .frame(width: videoRect.width, height: videoRect.height)
                        .position(x: videoRect.midX, y: videoRect.midY)
                    } else {
                        if !playback.isSecondaryASSActive {
                            ForEach(secondaryPlacedTextCues) { cue in
                                if let placement = cue.placement {
                                    SubtitleCuePlacementLayout(
                                        placement: placement,
                                        horizontalMargin: horizontalMargin,
                                        verticalMargin: verticalOffset
                                    ) {
                                        secondaryTextBody(cue, alignment: textAlignment(for: placement))
                                    }
                                    .frame(width: videoRect.width, height: videoRect.height)
                                    .position(x: videoRect.midX, y: videoRect.midY)
                                    .offset(y: liftOffset(for: placement))
                                }
                            }
                        }

                        if !secondaryPlainTextIsTop,
                           resolvedSecondary != .stackedAbovePrimary,
                           !secondaryActiveTextCues.isEmpty {
                            secondaryPlainTextStack(cues: secondaryActiveTextCues, scale: primaryHasPlainBottomText ? 0.92 : 1.0)
                                .frame(
                                    width: max(videoRect.width - horizontalMargin * 2, 1),
                                    height: max(geo.size.height - verticalOffset, 1),
                                    alignment: .bottom
                                )
                                .position(
                                    x: videoRect.midX,
                                    y: max(geo.size.height - verticalOffset, 1) / 2
                                )
                                .offset(y: controlsVisibleOffset)
                        }
                    }
                }
                .animation(.easeInOut(duration: 0.22), value: controlsVisible)

                // Top-pinned secondary plain text stays anchored to the top regardless of controls.
                if shouldRenderSecondaryPlainText,
                   secondaryPlainTextIsTop,
                   !secondaryActiveTextCues.isEmpty {
                    secondaryPlainTextStack(
                        cues: secondaryActiveTextCues,
                        scale: primaryHasPlainBottomText ? 0.92 : 1.0
                    )
                    .frame(
                        width: max(videoRect.width - horizontalMargin * 2, 1),
                        height: max(geo.size.height - verticalOffset, 1),
                        alignment: .top
                    )
                    .position(
                        x: videoRect.midX,
                        y: verticalOffset + max(geo.size.height - verticalOffset, 1) / 2
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func secondaryPlainTextStack(cues: [SubtitleCue], scale: CGFloat) -> some View {
        VStack(spacing: 8) {
            ForEach(cues) { cue in
                secondaryTextBody(cue, scale: scale)
            }
        }
    }

    @ViewBuilder
    private func textBody(_ cue: SubtitleCue, alignment: TextAlignment = .center) -> some View {
        switch cue.body {
        case .text(let string):
            // A translation is written in reading order, so only the file's own text is put back.
            if let translated = translation.translatedText(for: cue) {
                outlinedText(translated, alignment: alignment)
            } else if !stripsSDH {
                outlinedText(string, alignment: alignment, preFlipped: cuesArePreFlipped)
            } else if let shown = SubtitleSDHFilter.stripped(string) {
                // A cue that was only a description draws nothing.
                outlinedText(shown, alignment: alignment, preFlipped: cuesArePreFlipped)
            }
        case .richText(let runs):
            if let translated = translation.translatedText(for: cue) {
                outlinedText(translated, alignment: alignment)
            } else if !stripsSDH {
                outlinedRichText(runs, alignment: alignment, preFlipped: cuesArePreFlipped)
            } else {
                // A styled cue with nothing to remove keeps its styling. One
                // that loses a description is drawn as plain text.
                let whole = runs.map(\.text).joined()
                let shown = SubtitleSDHFilter.stripped(whole)
                if shown == whole {
                    outlinedRichText(runs, alignment: alignment, preFlipped: cuesArePreFlipped)
                } else if let shown {
                    outlinedText(shown, alignment: alignment, preFlipped: cuesArePreFlipped)
                }
            }
        case .image:
            EmptyView()
        }
    }

    @ViewBuilder
    private func secondaryTextBody(
        _ cue: SubtitleCue,
        alignment: TextAlignment = .center,
        scale: CGFloat = 1.0
    ) -> some View {
        switch cue.body {
        case .text(let string):
            let plain = playback.isSecondaryASSActive ? (ASSPlainTextFallback.text(from: string) ?? string) : string
            // A cue that was only a description draws nothing.
            if let shown = stripsSDH ? SubtitleSDHFilter.stripped(plain) : plain {
                outlinedText(shown, alignment: alignment, preFlipped: secondaryCuesArePreFlipped, scale: scale)
            }
        case .richText(let runs):
            if !stripsSDH {
                outlinedRichText(runs, alignment: alignment, preFlipped: secondaryCuesArePreFlipped, scale: scale)
            } else {
                // As in textBody: a styled cue with nothing to remove keeps
                // its styling, and one that loses a description is plain text.
                let whole = runs.map(\.text).joined()
                let shown = SubtitleSDHFilter.stripped(whole)
                if shown == whole {
                    outlinedRichText(runs, alignment: alignment, preFlipped: secondaryCuesArePreFlipped, scale: scale)
                } else if let shown {
                    outlinedText(shown, alignment: alignment, preFlipped: secondaryCuesArePreFlipped, scale: scale)
                }
            }
        case .image:
            EmptyView()
        }
    }

    private func outlinedText(
        _ string: String,
        alignment: TextAlignment,
        preFlipped: Bool = false,
        scale: CGFloat = 1.0
    ) -> some View {
        let appearance = textAppearance(alignment: alignment, scale: scale)
        let text = SubtitleAttributedText.make(plain: string, appearance: appearance, preFlipped: preFlipped)
        return OutlinedSubtitleText(text, appearance: appearance)
            .subtitleBackground(style: style)
    }

    private func outlinedRichText(
        _ runs: [SubtitleTextRun],
        alignment: TextAlignment,
        preFlipped: Bool,
        scale: CGFloat = 1.0
    ) -> some View {
        let appearance = textAppearance(alignment: alignment, scale: scale)
        let text = SubtitleAttributedText.make(runs: runs, appearance: appearance, preFlipped: preFlipped)
        return OutlinedSubtitleText(text, appearance: appearance)
            .subtitleBackground(style: style)
    }

    private func textAlignment(for placement: SubtitleTextPlacement) -> TextAlignment {
        let alignment = (1...9).contains(placement.alignment ?? 2) ? (placement.alignment ?? 2) : 2
        switch alignment % 3 {
        case 1: return .leading
        case 0: return .trailing
        default: return .center
        }
    }

    private func bitmapCue(_ image: SubtitleImage, videoRect: CGRect) -> some View {
        let canvas = image.canvasSize == .zero ? videoRect.size : image.canvasSize
        // Map composition canvas width-aligned and center-anchored onto the video rect.
        let scale = videoRect.width / max(canvas.width, 1)
        let mappedHeight = canvas.height * scale
        let canvasOriginY = videoRect.midY - mappedHeight / 2
        let frame = CGRect(
            x: videoRect.minX + image.position.origin.x * videoRect.width,
            y: canvasOriginY + image.position.origin.y * mappedHeight,
            width: image.position.width * videoRect.width,
            height: image.position.height * mappedHeight
        )
        return Image(decorative: image.cgImage, scale: 1, orientation: .up)
            .resizable()
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    /// Computes the on-screen video rectangle for the active aspect mode.
    private func displayedVideoRect(container: CGSize, video: CGSize, mode: PlayerAspectMode) -> CGRect {
        guard video.width > 1, video.height > 1,
              container.width > 1, container.height > 1 else {
            return CGRect(origin: .zero, size: container)
        }
        let videoAspect = video.width / video.height
        let containerAspect = container.width / container.height
        switch mode {
        case .stretch:
            return CGRect(origin: .zero, size: container)
        case .fit:
            if videoAspect > containerAspect {
                let h = container.width / videoAspect
                return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
            } else {
                let w = container.height * videoAspect
                return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
            }
        case .autoCrop:
            #if canImport(AetherEngine)
            if let fillArea = playback.fillPictureArea {
                return PictureFillGeometry.planeRect(
                    presentationSize: video,
                    area: fillArea,
                    bounds: container
                )
            }
            #endif
            if videoAspect > containerAspect {
                let h = container.width / videoAspect
                return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
            } else {
                let w = container.height * videoAspect
                return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
            }
        case .fill:
            if videoAspect > containerAspect {
                let w = container.height * videoAspect
                return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
            } else {
                let h = container.width / videoAspect
                return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
            }
        case .zoom:
            if videoAspect > containerAspect {
                let fitH = container.width / videoAspect
                let fillH = container.height
                let h = fitH + (fillH - fitH) * 0.5
                let w = h * videoAspect
                return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
            } else {
                let fitW = container.height * videoAspect
                let fillW = container.width
                let w = fitW + (fillW - fitW) * 0.5
                let h = w / videoAspect
                return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
            }
        }
    }
}

/// Settings → Subtitles → Strip SDH Subtitles, for text the app draws
/// itself (AetherEngine's text subtitles). MPVKit uses mpv's own filter.
enum SubtitleSDHFilter {
    private static let bracketed = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#)
    private static let parenthesised = try! NSRegularExpression(pattern: #"\([^)]*\)"#)
    /// A speaker label in capitals at the start of a line ("MAN:", "- DR. LEE:"). A clock
    /// time ("AT 10:30") is not one.
    private static let speakerLabel = try! NSRegularExpression(
        // At least two capital letters and at most three words, so "I:" and
        // a shouted sentence that happens to hold a colon are left alone.
        pattern: #"^(\s*-?\s*)(?=[^:\n]*[A-Z][^:\n]*[A-Z])[A-Z0-9.'#&-]{1,20}(?: [A-Z0-9.'#&-]{1,20}){0,2}:(?!\d)[ \t]*"#,
        options: [.anchorsMatchLines]
    )

    /// The text without sound descriptions and speaker labels, or nil when
    /// nothing is left of it.
    static func stripped(_ text: String) -> String? {
        var result = text
        for (expression, template) in [(bracketed, ""), (parenthesised, ""), (speakerLabel, "$1")] {
            result = expression.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template
            )
        }
        guard result != text else { return text }
        let lines = result.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            // A line left with only a dash or music notes had nothing but a description.
            .filter { !$0.trimmingCharacters(in: CharacterSet(charactersIn: "-\u{2013}\u{2014}♪♫ ")).isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// MPV decodes its active text subtitle through `sub-text`. When AI
/// translation is active MPV's own renderer stays hidden, and this host layer
/// immediately renders the original text until the translated replacement is
/// available. Bitmap subtitles remain entirely under MPV's renderer.
struct MPVSubtitleOverlay: View {
    @ObservedObject var translation: MPVSubtitleTranslationState
    let videoNaturalSize: CGSize
    let aspectMode: PlayerAspectMode
    let style: SubtitleStyle
    let controlsVisible: Bool

    private var textSize: CGFloat {
        min(max(CGFloat(style.textSize) / 100 * 55, 2), 125)
    }
    private var outlineWidth: CGFloat {
        guard style.outlineEnabled else { return 0 }
        let configured = CGFloat(min(max(style.outlineWidth, 1), 8))
        return min(configured, max(0.5, textSize * 0.3))
    }
    private var isTopAligned: Bool { style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame }
    private var controlsVisibleOffset: CGFloat {
        controlsVisible && !isTopAligned ? -PlayerSubtitleLayoutMetrics.controlsVisibleLiftPoints : 0
    }
    private var verticalOffset: CGFloat { CGFloat(style.subMarginY) }
    private var horizontalMargin: CGFloat { CGFloat(min(max(style.horizontalMargin, 0), 200)) }

    var body: some View {
        GeometryReader { geo in
            if let text = translation.displayText {
                let videoRect = displayedVideoRect(
                    container: geo.size,
                    video: videoNaturalSize,
                    mode: aspectMode
                )
                let appearance = subtitleTextAppearance(
                    style: style, textSize: textSize, outlineWidth: outlineWidth, alignment: .center
                )
                VStack(spacing: 8) {
                    OutlinedSubtitleText(SubtitleAttributedText.make(plain: text, appearance: appearance), appearance: appearance)
                        .subtitleBackground(style: style)
                    if translation.isTranslating {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                            Text("AI")
                            ProgressView().controlSize(.mini)
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.36), in: Capsule())
                    }
                }
                .frame(
                    width: max(videoRect.width - horizontalMargin * 2, 1),
                    height: max(geo.size.height - verticalOffset, 1),
                    alignment: isTopAligned ? .top : .bottom
                )
                .position(
                    x: videoRect.midX,
                    y: isTopAligned
                        ? verticalOffset + max(geo.size.height - verticalOffset, 1) / 2
                        : max(geo.size.height - verticalOffset, 1) / 2
                )
            }
        }
        .offset(y: controlsVisibleOffset)
        .animation(.easeInOut(duration: 0.22), value: controlsVisible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func displayedVideoRect(container: CGSize, video: CGSize, mode: PlayerAspectMode) -> CGRect {
        guard video.width > 1, video.height > 1,
              container.width > 1, container.height > 1 else {
            return CGRect(origin: .zero, size: container)
        }
        let videoAspect = video.width / video.height
        let containerAspect = container.width / container.height
        switch mode {
        case .stretch:
            return CGRect(origin: .zero, size: container)
        case .fit, .autoCrop:
            if videoAspect > containerAspect {
                let h = container.width / videoAspect
                return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
            } else {
                let w = container.height * videoAspect
                return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
            }
        case .fill:
            if videoAspect > containerAspect {
                let w = container.height * videoAspect
                return CGRect(x: (container.width - w) / 2, y: 0, width: w, height: container.height)
            } else {
                let h = container.width / videoAspect
                return CGRect(x: 0, y: (container.height - h) / 2, width: container.width, height: h)
            }
        case .zoom:
            if videoAspect > containerAspect {
                let fitH = container.width / videoAspect
                let fillH = container.height
                let h = fitH + (fillH - fitH) * 0.5
                let w = h * videoAspect
                return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
            } else {
                let fitW = container.height * videoAspect
                let fillW = container.width
                let w = fitW + (fillW - fitW) * 0.5
                let h = w / videoAspect
                return CGRect(x: (container.width - w) / 2, y: (container.height - h) / 2, width: w, height: h)
            }
        }
    }
}

/// Place ASS text at its authored alignment or explicit \pos anchor inside the video frame.
private struct SubtitleCuePlacementLayout: Layout {
    let placement: SubtitleTextPlacement
    let horizontalMargin: CGFloat
    let verticalMargin: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let alignment = (1...9).contains(placement.alignment ?? 2) ? (placement.alignment ?? 2) : 2
        let anchorX = CGFloat((alignment - 1) % 3) / 2
        let anchorY = 1 - CGFloat((alignment - 1) / 3) / 2
        let point: CGPoint
        if let position = placement.position {
            point = CGPoint(
                x: bounds.minX + position.x * bounds.width,
                y: bounds.minY + position.y * bounds.height
            )
        } else {
            point = CGPoint(
                x: bounds.minX + horizontalMargin + anchorX * max(bounds.width - 2 * horizontalMargin, 0),
                y: bounds.minY + verticalMargin + anchorY * max(bounds.height - 2 * verticalMargin, 0)
            )
        }
        let maxWidth = max(bounds.width - 2 * horizontalMargin, 1)
        let width = min(subview.sizeThatFits(.unspecified).width, maxWidth)
        subview.place(
            at: point,
            anchor: UnitPoint(x: anchorX, y: anchorY),
            proposal: ProposedViewSize(width: width, height: nil)
        )
    }
}

private struct SubtitleBackgroundModifier: ViewModifier {
    let style: SubtitleStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if style.backgroundEnabled {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Color(hex: style.backgroundColorHex)
                        .opacity(Double(min(max(style.backgroundOpacity, 0), 100)) / 100),
                    in: RoundedRectangle(cornerRadius: style.resolvedBackgroundRadius, style: .continuous)
                )
        } else {
            content
        }
    }
}

/// Subtitle Style → Drop shadow: black, at the shadow's opacity times the
/// text's, offset down and to the right by its size and softened by it.
private struct SubtitleShadowModifier: ViewModifier {
    let style: SubtitleStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if style.hasShadow {
            let size = CGFloat(style.resolvedShadowSize)
            content.shadow(
                color: .black.opacity(style.resolvedShadowOpacity * Double(min(max(style.textOpacity, 0), 100)) / 100),
                radius: size,
                x: size,
                y: size
            )
        } else {
            content
        }
    }
}

private extension View {
    /// The text's drop shadow, then the backdrop behind both.
    func subtitleBackground(style: SubtitleStyle) -> some View {
        modifier(SubtitleShadowModifier(style: style))
            .modifier(SubtitleBackgroundModifier(style: style))
    }
}

/// The host-drawn subtitle look from the user's subtitle style.
func subtitleTextAppearance(style: SubtitleStyle, textSize: CGFloat, outlineWidth: CGFloat,
                            alignment: TextAlignment) -> SubtitleTextAppearance {
    SubtitleTextAppearance(
        fontSize: textSize,
        fontFamily: SubtitleFontFamily(styleFontName: style.fontName),
        bold: style.bold,
        color: UIColor(Color(hex: style.textColorHex)),
        opacity: CGFloat(min(max(style.textOpacity, 0), 100)) / 100,
        outlineColor: UIColor(Color(hex: style.outlineColorHex)),
        outlineWidth: outlineWidth,
        kerning: CGFloat(style.subSpacing),
        alignment: {
            switch alignment {
            case .leading: return .left
            case .trailing: return .right
            default: return .center
            }
        }()
    )
}
