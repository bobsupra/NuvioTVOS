import SwiftUI
import UIKit

/// The screen on which the viewer sets where an opening, a recap, an ending, credits or a scene in them are.
struct SkipMarkingView: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var pictures: MarkingPictures
    let onBack: () -> Void

    private enum Focus: Hashable { case place, save, tryIt, change, remove, withoutInEpisode, withoutInSeason, what(SkipMarking.What) }
    @FocusState private var focus: Focus?
    /// Left or right is held.
    @State private var hold: Task<Void, Never>?
    @State private var isHeld = false
    @State private var isPressing = false
    @State private var swiped = 0
    @State private var isSwiping = false
    @State private var lastTouch = Date.distantPast

    private static let holdDelay = 0.45, holdPace = 0.2
    /// Points of a swipe for one jump, and for another jump's length.
    private static let swipe: CGFloat = 90, swipeUp: CGFloat = 220
    private static let width: CGFloat = 1560

    var body: some View {
        if let made = viewModel.marking {
            ZStack(alignment: .bottom) {
                if made.step == .trying {
                    trying
                } else {
                    Color.black.ignoresSafeArea()
                    // Above the rest, not under it: credits mostly stand in the middle of the picture.
                    still(made.shown)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 768, height: 432)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 40)
                    switch made.step {
                    case .choose: choice(made)
                    case .check: check(made)
                    default: place(made)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .onExitCommand(perform: onBack)
            .onAppear { focus = first(made) }
            .onChange(of: made.step) { _, _ in
                letGo()
                DispatchQueue.main.async { focus = viewModel.marking.map(first) }
            }
            .onDisappear(perform: letGo)
        }
    }

    private func first(_ made: SkipMarking) -> Focus {
        switch made.step {
        case .choose: .what(made.what)
        case .check: .save
        default: .place
        }
    }

    // MARK: What to mark

    private func choice(_ made: SkipMarking) -> some View {
        VStack(spacing: 34) {
            Text(L10n.string("player_mark_what", fallback: "What do you want to mark?"))
                .font(.system(size: 42, weight: .bold))
            HStack(alignment: .top, spacing: made.isFilm ? 28 : 20) {
                if !made.isFilm {
                    card(L10n.string("player_mark_recap", fallback: "Recap"), icon: "clock.arrow.circlepath", .recap)
                    card(L10n.string("player_mark_opening", fallback: "Opening"), icon: "music.note", .opening)
                }
                card(made.isFilm ? L10n.string("player_mark_credits", fallback: "Credits") : L10n.string("player_mark_ending", fallback: "Ending"), icon: "text.alignleft", .ending)
                card(
                    made.isFilm ? L10n.string("player_mark_scene_in_credits", fallback: "Scene in the Credits") : L10n.string("player_mark_scene_in_ending", fallback: "Scene in the Ending"),
                    icon: "film", .scene
                )
            }
            HStack(spacing: 24) {
                if !made.isFilm, viewModel.canSayWithoutOpening(ofSeason: false) {
                    button(
                        viewModel.isEpisodeWithoutOpening ? L10n.string("player_mark_with_opening_episode", fallback: "This Episode Does Have an Opening")
                            : L10n.string("player_mark_without_opening_episode", fallback: "This Episode Has No Opening"),
                        icon: viewModel.isEpisodeWithoutOpening ? "music.note" : "nosign", .withoutInEpisode
                    ) { viewModel.sayWithoutOpening(ofSeason: false) }
                }
                if !made.isFilm, viewModel.canSayWithoutOpening(ofSeason: true) {
                    button(
                        viewModel.isSeasonWithoutOpening ? L10n.string("player_mark_with_opening", fallback: "This Season Does Have an Opening")
                            : L10n.string("player_mark_without_opening", fallback: "This Season Has No Opening"),
                        icon: viewModel.isSeasonWithoutOpening ? "music.note" : "nosign", .withoutInSeason
                    ) { viewModel.sayWithoutOpening(ofSeason: true) }
                }
                if !viewModel.markedSkipIntervals.isEmpty {
                    button(L10n.string("player_mark_remove", fallback: "Remove My Times"), icon: "trash", .remove) { viewModel.removeAllMarks() }
                }
            }
            .frame(minHeight: 72)
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 74)
        .focusSection()
    }

    private func card(_ title: String, icon: String, _ what: SkipMarking.What) -> some View {
        let isFocused = focus == .what(what), isOff = what == .scene && !viewModel.canMarkScene, isFilm = viewModel.isMarkingFilm
        return Button { if !isOff { viewModel.chooseMark(what) } } label: {
            HStack(spacing: isFilm ? 22 : 18) {
                Image(systemName: icon).font(.system(size: 36, weight: .semibold)).frame(width: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 31, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(viewModel.markDetail(of: what))
                        .font(.system(size: 22, weight: .medium).monospacedDigit())
                        .foregroundColor(isFocused ? .black.opacity(0.62) : .white.opacity(0.62))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
            }
            .foregroundColor(isFocused ? .black : .white)
            .padding(.horizontal, isFilm ? 30 : 24)
            .frame(width: isFilm ? 500 : 425, height: 128)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(isFocused ? Color.white : .white.opacity(0.1)))
            .opacity(isOff ? 0.45 : 1)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focus, equals: .what(what))
    }

    // MARK: The beginning and the end

    private func place(_ made: SkipMarking) -> some View {
        let isAtEnd = made.step == .end && made.end == nil
        return Button { if !isHeld { viewModel.markingSelect() } } label: {
            VStack(spacing: 18) {
                HStack {
                    Text(Self.question(made)).font(.system(size: 40, weight: .bold))
                    Spacer()
                    jumps(made)
                }
                .frame(width: Self.width)
                Tape(
                    center: isAtEnd ? made.duration : Double(made.shown), scale: Self.scale(made.jump), jump: made.jump, duration: made.duration,
                    marked: made.step == .start ? nil : Double(made.start)...(made.end.map(Double.init) ?? made.duration),
                    ending: made.ending.map { Double($0.from)...Double($0.to) }
                )
                .frame(width: Self.width, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .animation(.easeOut(duration: 0.18), value: made.shown)
                .animation(.easeInOut(duration: 0.28), value: made.jump)
                strip(made)
                Text(isAtEnd ? Self.endName(made) : PlayerTime.formatted(time: Double(made.shown)))
                    .font(.system(size: 58, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
                guide(made)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 44)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focus, equals: .place)
        // A remote's presses and swipes come from the catcher below, which knows how long they last. This is for a keyboard.
        .onMoveCommand { direction in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard !isPressing, !isSwiping, Date().timeIntervalSince(lastTouch) > 0.35 else { return }
                go(direction)
            }
        }
        .background(remote)
    }

    private func go(_ direction: MoveCommandDirection) {
        switch direction {
        case .left: viewModel.moveMark(by: -1)
        case .right: viewModel.moveMark(by: 1)
        case .up: viewModel.changeMarkingJump(isWider: true)
        case .down: viewModel.changeMarkingJump(isWider: false)
        @unknown default: break
        }
    }

    private var remote: some View {
        RemoteTouchCatcher(
            allowsSimultaneousTap: { true },
            isActive: { [.start, .end].contains(viewModel.marking?.step) },
            onBegan: { (swiped, isSwiping) = (0, true) },
            onMoved: { dx, dy in
                guard !isPressing, abs(dx) > abs(dy) else { return }
                let steps = Int(dx / Self.swipe)
                guard steps != swiped else { return }
                viewModel.moveMark(by: steps - swiped)
                swiped = steps
            },
            onEnded: { dx, dy in
                if !isPressing, swiped == 0, abs(dy) > Self.swipeUp, abs(dy) > abs(dx) * 2 { viewModel.changeMarkingJump(isWider: dy < 0) }
                (swiped, isSwiping, lastTouch) = (0, false, Date())
            },
            onPressBegan: { press in
                (isPressing, lastTouch) = (true, Date())
                switch press {
                case .upArrow: go(.up)
                case .downArrow: go(.down)
                case .leftArrow, .rightArrow:
                    let direction: MoveCommandDirection = press == .leftArrow ? .left : .right
                    go(direction)
                    hold?.cancel()
                    hold = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(Self.holdDelay))
                        while !Task.isCancelled {
                            isHeld = true
                            go(direction)
                            try? await Task.sleep(for: .seconds(Self.holdPace))
                        }
                    }
                default: break
                }
            },
            onPressEnded: { _ in letGo() }
        )
    }

    private func letGo() {
        hold?.cancel()
        (hold, isHeld, isPressing, lastTouch) = (nil, false, false, Date())
    }

    static func question(_ made: SkipMarking) -> String {
        let isStart = made.step == .start
        return switch made.what {
        case .opening: isStart ? L10n.string("player_mark_opening_begins", fallback: "Where does the opening begin?") : L10n.string("player_mark_opening_ends", fallback: "Where does the opening end?")
        case .recap: isStart ? L10n.string("player_mark_recap_begins", fallback: "Where does the recap begin?") : L10n.string("player_mark_recap_ends", fallback: "Where does the recap end?")
        case .scene: isStart ? L10n.string("player_mark_scene_begins", fallback: "Where does the scene begin?") : L10n.string("player_mark_scene_ends", fallback: "Where does the scene end?")
        case .ending where made.isFilm: isStart ? L10n.string("player_mark_credits_begin", fallback: "Where do the credits begin?") : L10n.string("player_mark_credits_end", fallback: "Where do the credits end?")
        case .ending: isStart ? L10n.string("player_mark_ending_begins", fallback: "Where does the ending begin?") : L10n.string("player_mark_ending_ends", fallback: "Where does the ending end?")
        }
    }

    /// One part of an ending or an opening is known in the next episodes by its music.
    static func note(_ made: SkipMarking) -> String {
        if made.isFilm { return L10n.string("player_mark_kept_movie", fallback: "Kept for this movie") }
        return made.what == .recap || made.intervals.count > 1 ? L10n.string("player_mark_kept_episode", fallback: "Kept for this episode")
            : L10n.string("player_mark_next_by_sound", fallback: "The next episodes are searched by its sound")
    }

    static func endName(_ made: SkipMarking) -> String {
        made.isFilm ? L10n.string("player_mark_end_of_movie", fallback: "End of the Movie") : L10n.string("player_mark_end_of_episode", fallback: "End of the Episode")
    }

    /// How it is done, step by step, with the one that is next.
    private func guide(_ made: SkipMarking) -> some View {
        VStack(spacing: 12) {
            if made.step == .end, made.end == nil {
                Text(L10n.string("player_mark_nothing_follows", fallback: "OK if nothing follows  ·  Left if a scene comes after it")).font(.system(size: 27, weight: .semibold))
            } else {
                HStack(spacing: 16) {
                    guideStep(1, L10n.string("player_mark_step_near", fallback: "Left and right: get near it"), isNow: made.jump > 1)
                    arrow
                    guideStep(2, L10n.string("player_mark_step_exact", fallback: "Down to 1 s: the exact second"), isNow: made.jump == 1)
                    arrow
                    guideStep(
                        3, made.step == .start ? L10n.string("player_mark_step_begin", fallback: "OK sets the beginning") : L10n.string("player_mark_step_end", fallback: "OK sets the end"),
                        isNow: made.jump == 1
                    )
                }
            }
            Text(L10n.string("player_mark_keys", fallback: "Hold left or right to go faster  ·  Up for bigger jumps  ·  Back returns a step"))
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
        }
        .animation(.easeInOut(duration: 0.2), value: made.jump == 1)
    }

    private var arrow: some View {
        Image(systemName: "chevron.right").font(.system(size: 18, weight: .bold)).foregroundColor(.white.opacity(0.35))
    }

    private func guideStep(_ number: Int, _ text: String, isNow: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.system(size: 21, weight: .bold))
                .foregroundColor(isNow ? .black : .white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.white.opacity(isNow ? 1 : 0.2)))
            Text(text).font(.system(size: 27, weight: .semibold)).foregroundColor(.white.opacity(isNow ? 1 : 0.7))
        }
        .fixedSize()
    }

    /// How far one press goes.
    private func jumps(_ made: SkipMarking) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 20, weight: .bold)).foregroundColor(.white.opacity(0.6)).padding(.trailing, 8)
            ForEach(SkipMarking.jumps, id: \.self) { jump in
                Text(jump >= 60 ? "\(jump / 60) min" : "\(jump) s")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(jump == made.jump ? .black : .white.opacity(0.6))
                    .fixedSize()
                    .padding(.horizontal, 13)
                    .frame(height: 42)
                    .background { if jump == made.jump { Capsule().fill(.white) } }
            }
        }
    }

    /// Points for a second.
    private static func scale(_ jump: Int) -> Double {
        switch jump {
        case 300: 0.3
        case 60: 0.9
        case 30: 1.8
        case 20: 2.7
        case 10: 5.4
        default: 36
        }
    }

    private func strip(_ made: SkipMarking) -> some View {
        HStack(spacing: 14) {
            ForEach(-MarkingPictures.around...MarkingPictures.around, id: \.self) { side in
                let second = made.shown + side * made.jump, isMiddle = side == 0, isThere = second >= 0 && second <= made.last
                VStack(spacing: 5) {
                    Group {
                        if isThere { still(second).aspectRatio(contentMode: .fill) } else { Color.white.opacity(0.04) }
                    }
                    .frame(width: isMiddle ? 240 : 192, height: isMiddle ? 135 : 108)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isMiddle ? Color.white : .white.opacity(0.18), lineWidth: isMiddle ? 5 : 1)
                    }
                    Text(isThere ? PlayerTime.formatted(time: Double(second)) : " ")
                        .font(.system(size: 19, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(isMiddle ? 1 : 0.55))
                }
            }
        }
        .frame(height: 164)
        // Time goes to the right in every language, as on the line above it.
        .environment(\.layoutDirection, .leftToRight)
    }

    /// Grey until it has come.
    @ViewBuilder
    private func still(_ second: Int) -> some View {
        if let picture = pictures.pictures[second] {
            Image(decorative: picture, scale: 1).resizable()
        } else {
            Color(white: 0.09).overlay { ProgressView().tint(.white.opacity(0.6)) }
        }
    }

    // MARK: Checking it

    private func check(_ made: SkipMarking) -> some View {
        VStack(spacing: 28) {
            Text(made.intervals.last?.label ?? "")
                .font(.system(size: 42, weight: .bold))
            VStack(spacing: 6) {
                ForEach(made.intervals) { part in
                    Text("\(PlayerTime.formatted(time: part.startTime)) – \(part.reachesEnd(of: made.duration) ? Self.endName(made) : PlayerTime.formatted(time: part.endTime))")
                        .font(.system(size: made.intervals.count > 1 ? 38 : 54, weight: .bold).monospacedDigit())
                }
            }
            whole(made)
            HStack(spacing: 26) {
                button(L10n.string("player_mark_try", fallback: "Try It"), icon: "play.fill", .tryIt) { viewModel.tryMark() }
                button(L10n.string("tvos_common_save", fallback: "Save"), icon: "checkmark", .save) { viewModel.saveMark() }
                button(L10n.string("tvos_profile_avatar_change", fallback: "Change"), icon: "arrow.uturn.backward", .change) { viewModel.changeMark() }
            }
            Text(Self.note(made))
                .font(.system(size: 24, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 70)
        .focusSection()
    }

    /// All its parts on the whole video.
    private func whole(_ made: SkipMarking) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.22)).frame(width: Self.width, height: 10)
            ForEach(made.intervals) { part in
                Capsule().fill(Color.orange)
                    .frame(width: max(10, (part.endTime - part.startTime) / made.duration * Self.width), height: 10)
                    .offset(x: part.startTime / made.duration * Self.width)
            }
        }
        .frame(width: Self.width, height: 14)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func button(_ title: String, icon: String, _ key: Focus, action: @escaping () -> Void) -> some View {
        let isFocused = focus == key
        return Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 24, weight: .bold))
                Text(title).font(.system(size: 28, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundColor(isFocused ? .black : .white)
            .padding(.horizontal, 42)
            .frame(height: 72)
            .modifier(PlayerGlassCapsuleBackground(filled: isFocused))
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focus, equals: key)
    }

    // MARK: Trying it

    private var trying: some View {
        Button { } label: {
            Text(viewModel.markingNote ?? " ")
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 40)
                .frame(height: 78)
                .modifier(PlayerGlassCapsuleBackground(filled: false))
                .padding(.bottom, 70)
        }
        .buttonStyle(PosterCardButtonStyle())
        .focusEffectDisabledIfAvailable()
        .focused($focus, equals: .place)
        .onMoveCommand { _ in }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// The line with the times, close up: it moves under a needle that stays in the middle.
private struct Tape: View, Animatable {
    var center: Double
    var scale: Double
    let jump: Int
    let duration: Double
    /// What is being marked, and the ending a scene is looked for in.
    let marked: ClosedRange<Double>?
    let ending: ClosedRange<Double>?

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(center, scale) }
        set { (center, scale) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2
            func x(_ second: Double) -> CGFloat { middle + (second - center) * scale }
            func band(_ range: ClosedRange<Double>, _ color: Color, from top: CGFloat, height: CGFloat) {
                context.fill(Path(CGRect(x: x(range.lowerBound), y: top, width: (range.upperBound - range.lowerBound) * scale, height: height)), with: .color(color))
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.03)))
            band(0...duration, .white.opacity(0.09), from: 0, height: size.height)
            if let ending { band(ending, .orange.opacity(0.28), from: 0, height: size.height) }
            if let marked { band(marked, ending == nil ? .orange.opacity(0.65) : .cyan.opacity(0.6), from: 0, height: size.height) }
            let fine = scale > 20 ? 1.0 : Double(max(jump, 10))
            let wide = switch fine {
            case 1: 5.0
            case 30: 120.0
            case 60: 300.0
            case 300: 900.0
            default: 60.0
            }
            let from = max(0, ((center - middle / scale) / fine).rounded(.down) * fine), to = min(duration, center + middle / scale)
            for second in stride(from: from, through: max(from, to), by: fine) {
                let isWide = second.truncatingRemainder(dividingBy: wide) == 0
                context.fill(
                    Path(CGRect(x: x(second) - 1, y: size.height - (isWide ? 44 : 24), width: isWide ? 3 : 2, height: isWide ? 44 : 24)),
                    with: .color(.white.opacity(isWide ? 0.85 : 0.4))
                )
                if isWide {
                    context.draw(Text(PlayerTime.formatted(time: second)).font(.system(size: 24, weight: .semibold).monospacedDigit()).foregroundColor(.white), at: CGPoint(x: x(second), y: 30))
                }
            }
            context.fill(Path(roundedRect: CGRect(x: middle - 3, y: 0, width: 6, height: size.height), cornerRadius: 3), with: .color(.white))
        }
    }
}
