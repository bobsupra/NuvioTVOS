import Combine
import Foundation
import SwiftUI

/// What the tabs of Nuvio hold, for the pages of the phone or the tablet: Home, Search, Library, the calendar and
/// Settings. They are read there, and what is tapped opens on the television.
@MainActor
final class PhoneMenu {
    static let shared = PhoneMenu()

    private weak var models: TVTabModels?
    var tabs: TVTabModels? {
        get { own == nil ? models : Self.shared.models }
        set { models = newValue }
    }
    /// The phone that plays for itself has a menu of its own.
    weak var own: PhoneOwn?
    private var other: String? { own?.otherProfile }
    /// What only such a phone has: Home and the calendar of its profile, and the row that it has open in full.
    private var house: PhoneHome?
    private var almanac: PhoneCalendar?
    private var shelf: PhoneShelf?
    private var libraryLook = LibraryLook()
    private(set) var live: PhoneLive?
    var profiles: [Profile] = []

    /// Those that a phone may play under. One behind a PIN only while the television has it open.
    var offered: [Profile] { profiles.filter { !$0.isPinProtected || $0.id == ProfileSettings.televisionProfileID } }
    /// The profile that is on, as the sidebar shows it.
    var who: (name: String, avatar: String)?

    private struct Title {
        let id: String
        let type: String
        let picture: URL?
        var name = ""
        var isResumable = false
        /// For the large picture and the words above the rows of Home.
        var meta: NuvioMeta?
        var item: ContinueWatchingItem?
    }

    /// How the library of a phone with its own profile is sorted. The television's stays as it is.
    private struct LibraryLook {
        var sort = LibraryViewModel.SortOption.dateAdded
        var group = LibraryViewModel.GroupOption.none
        var type: String?
        var genre: String?
        var status: LibraryListStatus?
    }

    /// By the mark the page knows it by. An id of an add-on may hold anything, so it stays here.
    private var titles: [String: Title] = [:]
    private var rows: [String: String] = [:]
    private var search: SearchViewModel?
    private var searching: Set<AnyCancellable> = []
    private var discover: DiscoverViewModel?
    private var discovering: AnyCancellable?
    /// The calendar that the phone looks at. The television's own stays where it is.
    private var month = CalendarDay(date: Date()).firstOfMonth
    private var day = CalendarDay(date: Date())
    private var status: CalendarEntryStatusModel?
    private var stills: [String: URL] = [:]
    /// Those of a title's cast and of the search, by the mark the page knows them by.
    private var people: [String: TmdbPersonMetadata] = [:]
    private var asking: Task<Void, Never>?
    /// The page that was told last.
    private var last = ""

    /// Each part a message of its own: one holds at most 64 KB, and only what has changed is sent again.
    typealias Say = @MainActor (String, Any) -> Void

    func tell(_ page: String, category: String?, say: @escaping Say) {
        // What a page needs goes when another one opens.
        if page != "search" { discover = nil; discovering = nil }
        if page != "calendar" { status?.cancelAvailability(); status = nil }
        shelf?.leave()
        shelf = nil
        look(say)
        // As when the television opens it: files may be gone.
        if page == "downloads", last != page { DownloadManager.shared.checkFiles() }
        last = page
        leaveLive()
        switch page {
        case "livetv":
            let id = own?.profile.id ?? ProfileSettings.televisionProfileID ?? ""
            if live?.profile != id { live = PhoneLive(profile: id) }
            live?.tell(say)
        case "home": home(say)
        case "library": library(say)
        case "calendar": calendar(say)
        case "settings": settings(category, say)
        case "search": found(say); browse(say)
        case "downloads": PhoneDownloads.tell(say)
        case "party": party(say)
        default: break
        }
    }

    /// Nobody plays under its profile any more.
    func leave() {
        house?.leave()
        almanac?.leave()
        shelf?.leave()
        status?.cancelAvailability()
        live?.leave()
        live = nil
    }

    /// The channels stay only for their page, and for the one that a phone plays by itself.
    func leaveLive() {
        guard last != "livetv", own?.film?.live == nil else { return }
        live?.leave()
        live = nil
    }

    /// On the television.
    func tune(_ mark: String) {
        guard let channel = live?.channel(mark) else { return }
        // From one channel to another as with the remote, without leaving the player.
        if let player = PhoneRemote.shared.video.player, player.canShowLiveChannelsPanel {
            player.presentLiveZapBanner(channel: channel, subtitle: nil, programmes: IPTVLivePlaybackBridge.shared.programmes(for: channel))
            return player.switchLiveChannel(to: channel)
        }
        go("place", ["channel": channel.id])
    }

    func party(_ say: Say) {
        PhoneParty.shared.tell(say) { keep(id: $0.metaID, type: $0.metaType, name: $0.title, year: nil, rating: nil, genres: nil, picture: $0.poster) }
    }

    /// A Watch Party for the title whose page is open, for one of its episodes when it is a series.
    func host(_ mark: String, season: Int?, episode: Int?) {
        guard let page, page.mark == mark, let meta = page.model.uiState.meta else { return }
        PhoneParty.shared.create(meta, meta.isSeries ? meta.videos?.first { $0.season == season && $0.episode == episode } : nil)
    }

    /// What comes later is still for the phone's own profile.
    private func within(_ work: () -> Void) { if let own { own.under(work) } else { work() } }

    private func flag(_ key: String, _ standard: Bool) -> Bool { ProfileSettings.current.object(forKey: key) as? Bool ?? standard }

    private var accent: String { SettingsAccent.color(for: ProfileSettings.current.string(forKey: SettingsKey.theme) ?? SettingsAccent.white.rawValue).phoneHex }

    /// How the television draws its pages: its tabs with their icons, and what Settings say about the cards.
    private func look(_ say: Say) {
        let who = own.map { (name: $0.profile.name, avatar: $0.profile.avatarId) } ?? Self.shared.who
        let layout = ProfileSettings.current.string(forKey: SettingsKey.homeLayout) ?? "Modern", isWide = flag(SettingsKey.landscapePosters, false)
        // Filled, as in Nuvio's icon sidebar.
        let sign = { (name: String) in
            let filled = name.hasSuffix(".fill") ? name : name + ".fill"
            return PhoneStreams.shared.symbol(UIImage(systemName: filled) == nil ? name : filled)
        }
        var told: [String: Any] = [
            "l": TVTab.allCases.map { ["i": $0.phoneMark, "n": $0.title, "p": $0 == .liveTV ? PhoneStreams.shared.symbol($0.symbol) : sign($0.symbol)] },
            "now": sign("play"), "far": sign("appletvremote.gen4"), "me": String((who?.name ?? "").prefix(40)),
        ]
        if let url = who.flatMap({ AvatarCatalogStore.shared.imageURL(for: $0.avatar) }) {
            told["p"] = PhoneStreams.shared.logo(url)
            told["bg"] = (AvatarCatalogStore.shared.item(for: who?.avatar ?? "")?.backgroundColor ?? Color(red: 0.12, green: 0.30, blue: 0.55)).phoneHex
        } else { told["p"] = PhoneStreams.shared.symbol("sparkles") }
        told["own"] = Self.shared.offered.map { one in
            var line: [String: Any] = ["i": PhonePlayer.mark(one.id), "n": String(one.name.prefix(40))]
            if let url = AvatarCatalogStore.shared.imageURL(for: one.avatarId) { line["p"] = PhoneStreams.shared.logo(url) }
            return line
        }
        say("tabs", told)
        say("cards", [
            "names": flag(SettingsKey.posterLabels, false), "wide": isWide, "cw": isWide || flag(SettingsKey.continueWatchingLandscape, false),
            "grows": layout == "Modern" && flag(SettingsKey.focusedPosterBackdropEnabled, true) && !isWide, "from": flag(SettingsKey.catalogAddonNames, true), "a": accent,
        ] as [String: Any])
    }

    // MARK: Home

    /// The rows of Home: the television's, or those of the phone's own profile, where that one was ever set up here.
    private var sections: [TVHomeSection] {
        guard let other, ProfileSettings.hasSettings(other) else { return tabs?.home.sections ?? [] }
        return house?.sections ?? []
    }

    private func home(_ say: @escaping Say) {
        guard let store = tabs?.home else { return }
        if let other, ProfileSettings.hasSettings(other) {
            let mine = house ?? PhoneHome()
            house = mine
            mine.load(for: other) { [weak self] in self?.within { if self?.last == "home" { self?.home(say) } } }
        }
        var index: [[String: Any]] = []
        let watching = other.map { ContinueWatchingStore.items(ofProfile: $0).filter { !$0.meta.name.isEmpty } }
            ?? PlexContinueWatchingMerge.mergedNow(into: ContinueWatchingStore.items()).filter { !ContinueWatchingDismissStore.isDismissed($0) && !$0.meta.name.isEmpty }
        if !watching.isEmpty {
            index.append(["i": "cw", "t": L10n.string("home_continue_watching", fallback: "Continue Watching")])
            say("row:cw", watching.prefix(20).map { item in
                var line = line(item.meta, isResumable: true)
                if item.duration > 0 { line["p"] = (min(1, item.position / item.duration) * 100).rounded() / 100 }
                if let mark = line["i"] as? String { titles[mark]?.item = item }
                if let episode = item.episodeLabel { line["e"] = episode }
                if let name = item.episodeDisplayTitle, !hides(item) { line["m"] = String(name.prefix(80)) }
                line["b"] = item.isUpNextEntry ? item.upNextBadgeText : [item.episodeLabel, item.remainingText].compactMap { $0 }.joined(separator: " • ")
                if item.isUpNextEntry { line["p"] = nil }
                return line
            })
        }
        let sections = sections.filter { $0.id != TVHomeSection.continueWatchingId }.prefix(40)
        for section in sections {
            let mark = PhonePlayer.mark(section.id)
            rows[mark] = section.id
            var head: [String: Any] = ["i": mark, "t": String(section.title.prefix(80))]
            if let addon = section.addonName, !addon.isEmpty { head["s"] = String(addon.prefix(60)) }
            if !section.collectionFolders.isEmpty {
                head["f"] = true
                say("row:" + mark, section.collectionFolders.prefix(24).map { folder in
                    let id = VoiceShortcut.folderID(collection: folder.collectionId, folder: folder.folderId), mark = PhonePlayer.mark(id)
                    rows[mark] = id
                    titles[mark] = Title(id: id, type: "folder", picture: folder.coverImageUrl.flatMap(URL.init(string:)))
                    var line: [String: Any] = ["i": mark, "n": String(folder.title.prefix(80))]
                    if let emoji = folder.coverEmoji, !emoji.isEmpty { line["j"] = String(emoji.prefix(4)) }
                    return line
                })
            } else if section.items.isEmpty {
                // Home asks for its lower rows only once somebody gets to them. The phone's rows are all in reach.
                guard section.isLoadingPlaceholder || section.hasMore else { continue }
                if house == nil { store.prioritizeDeferredCatalogRow(sectionID: section.id) }
                head["w"] = true
            } else {
                say("row:" + mark, section.items.prefix(24).map { line($0) })
            }
            index.append(head)
        }
        // Nothing yet isn't the same as nothing at all.
        if index.isEmpty, house?.isLoading == true { return }
        say("home", index)
    }

    /// The name of an episode that nobody has seen, where Settings hide it.
    private func hides(_ item: ContinueWatchingItem) -> Bool { item.isUpNextEntry && flag(SettingsKey.hideUnwatchedEpisodeTitles, false) }

    /// The large picture of Home with the words over it, about the card that was touched last.
    func top(_ mark: String, say: Say) {
        guard let title = titles[mark], let meta = title.meta else { return }
        let item = title.item, short = { (text: String?) in String((text ?? "").prefix(120)) }
        let episode = item.flatMap { hides($0) ? $0.episodeLabel : $0.episodeDisplayLine }
        let date = episode == nil ? NuvioDateDisplay.formattedDate(meta.released ?? meta.releaseInfo) ?? meta.year.map(String.init) : meta.releaseInfo ?? meta.year.map(String.init)
        var told: [String: Any] = [
            "i": mark, "n": short(meta.name),
            "l": [episode ?? meta.localizedTypeLabel, meta.genres?.first, episode == nil ? NuvioRuntimeDisplay.formatted(meta.runtime) : nil, date].compactMap { $0 }.filter { !$0.isEmpty }.map(short),
        ]
        if let badge = meta.statusBadgeLabel { told["box"] = badge }
        if flag(SettingsKey.homeHeroRatingsEnabled, true) { told["rates"] = rates(AddonRatingsService.heroDisplayRatings(for: meta, fetched: AddonRatingsService.cachedHeroRatings(for: meta))) }
        if let item { told["left"] = item.isUpNextEntry ? item.upNextBadgeText : item.remainingText.uppercased() }
        if item?.isUpNextEntry == true, flag(SettingsKey.hideUnwatchedEpisodeDescriptions, false) {
            told["a"] = L10n.string("details_spoiler_hidden_description", fallback: "Description hidden to avoid spoilers.")
        } else if let about = [item?.episodeOverview, meta.description].compactMap({ $0 }).first(where: { !$0.isEmpty }) { told["a"] = String(about.prefix(420)) }
        if meta.logoUrl.flatMap(URL.init(string:)) != nil { told["logo"] = true }
        if meta.backdropUrl.flatMap(URL.init(string:)) != nil { told["wide"] = true }
        say("top", told)
    }

    private func rates(_ ratings: [NuvioExternalRating]) -> [[String: Any]] {
        TvRatingBadge.badges(from: ratings).prefix(8).map { badge in
            var line: [String: Any] = ["n": String(badge.visual.displayName.prefix(40)), "v": badge.formattedValue]
            if let name = badge.visual.assetName { line["p"] = PhoneStreams.shared.asset(name, isGlyph: false) }
            return line
        }
    }

    /// A row in full or a folder, on the phone's own page.
    /// - Parameter tab: another one of the folder's.
    func whole(_ mark: String, tab: Int?, more: Bool, say: @escaping Say) {
        if shelf?.mark != mark {
            shelf?.leave()
            shelf = nil
            guard let id = rows[mark] else { return say("whole", ["i": mark, "gone": true]) }
            let changed: @MainActor () -> Void = { [weak self] in self?.within { self?.tellShelf(say) } }
            for section in sections {
                if section.id == id, section.collectionFolders.isEmpty { shelf = PhoneShelf(mark, row: section, changed: changed) }
                if let folder = section.collectionFolders.first(where: { VoiceShortcut.folderID(collection: $0.collectionId, folder: $0.folderId) == id }) {
                    shelf = PhoneShelf(mark, folder: folder, changed: changed)
                }
            }
            guard shelf != nil else { return say("whole", ["i": mark, "gone": true]) }
        }
        if let tab { shelf?.open(tab: tab) }
        if more { shelf?.more() }
        tellShelf(say)
    }

    private func tellShelf(_ say: Say) { shelf?.tell({ line($0) }, say) }

    // MARK: Library

    private typealias Choice = (id: String, name: String, isPicked: Bool)

    /// One of the menus over a page: what it is set to, and what else it could be.
    private func menu(_ id: String, _ name: String?, _ choices: [Choice]) -> [String: Any] {
        let picked = choices.first(where: \.isPicked)?.name ?? ""
        return ["i": id, "n": name.map { "\($0): \(picked)" } ?? picked, "l": choices.prefix(120).map { ["i": $0.id, "n": String($0.name.prefix(60)), "on": $0.isPicked] as [String: Any] }]
    }

    private func library(_ say: Say) {
        guard let library = tabs?.library else { return }
        if other == nil, library.items.isEmpty, !library.isLoading { Task { await library.loadLibraryAndWait() } }
        var look = LibraryLook(sort: library.sortOption, group: library.groupOption, type: library.contentTypeFilter, genre: library.genreFilter, status: library.statusFilter)
        let all = other.map { LibraryStore.items(forProfileId: $0).sorted { $0.addedAt > $1.addedAt }.map(\.stremioMeta) } ?? library.items
        let types = LibraryViewModel.contentTypes(of: all), genres = LibraryViewModel.genres(of: all)
        let groups: [String: [StremioMeta]]
        if own == nil { groups = library.sortedAndGroupedItems } else {
            look = libraryLook
            if let type = look.type, !types.contains(type) { look.type = nil }
            if let genre = look.genre, !genres.contains(genre) { look.genre = nil }
            groups = LibraryViewModel.arranged(
                all, statusMap: look.status == nil ? [:] : LibraryStore.statusMap(forProfileId: other ?? LibraryStore.activeProfileId), sortOption: look.sort, groupOption: look.group,
                contentTypeFilter: look.type, genreFilter: look.genre, statusFilter: look.status)
        }
        let isLoading = other == nil && library.isLoading, every = L10n.string("library_type_all", fallback: "All")
        var left = 400
        let lines = groups.keys.sorted().map { group -> [String: Any] in
            let items = (groups[group] ?? []).prefix(left)
            left -= items.count
            var part: [String: Any] = ["l": items.map { item in
                keep(
                    id: item.id, type: item.contentType, name: item.name, year: item.year.map(String.init) ?? item.releaseInfo,
                    rating: item.imdbRating.flatMap(Double.init), genres: nil, picture: item.poster,
                    meta: titles[PhonePlayer.mark("\(item.contentType):\(item.id)")]?.meta ?? item.asNuvioMeta
                )
            }]
            if look.group != .none { part["t"] = group.capitalized }
            return part
        }
        let isEmpty = all.isEmpty
        say("library", [
            "t": L10n.string("library_title", fallback: "Library"), "busy": isLoading, "l": lines,
            "none": isEmpty
                ? [L10n.string("library_empty_title", fallback: "Your library is empty"), L10n.string("library_empty_message", fallback: "Titles you add to your library will appear here.")]
                : [L10n.string("library_filter_empty_title", fallback: "No matching titles"), L10n.string("library_filter_empty_message", fallback: "Try changing or clearing your filters.")],
            "menus": [
                menu("sort", L10n.string("library_filter_sort", fallback: "Sort"), LibraryViewModel.SortOption.allCases.map { ($0.rawValue, $0.localizedTitle, $0 == look.sort) }),
                menu("group", L10n.string("tvos_library_group", fallback: "Group"), LibraryViewModel.GroupOption.allCases.map { ($0.rawValue, $0.localizedTitle, $0 == look.group) }),
                menu("type", L10n.string("tvos_library_content", fallback: "Content"), [("", every, look.type == nil)] + types.map { ($0, LibraryViewModel.typeLabel($0), $0 == look.type) }),
                menu("status", L10n.string("library_filter_status", fallback: "Status"), [("", every, look.status == nil)] + LibraryListStatus.allCases.map { ($0.rawValue, $0.localizedTitle, $0 == look.status) }),
                menu("genre", L10n.string("library_filter_genre", fallback: "Genre"), [("", every, look.genre == nil)] + genres.map { ($0, $0, $0 == look.genre) }),
            ],
        ] as [String: Any])
    }

    // MARK: Calendar

    private func calendar(_ say: @escaping Say) {
        let state: CalendarViewModel.State, isRefreshing: Bool, short = { (text: String?) in String((text ?? "").prefix(100)) }
        var known: CalendarResult?
        if let other {
            let mine = almanac ?? PhoneCalendar()
            almanac = mine
            mine.loadIfNeeded(for: other) { [weak self] in self?.within { if self?.last == "calendar" { self?.calendar(say) } } }
            (state, isRefreshing) = (mine.state, mine.isRefreshing)
            if case .loaded(let result, _) = state { known = result }
        } else {
            let model = CalendarViewModel.shared
            model.loadIfNeeded(maxAge: 3 * 3600)
            (state, isRefreshing, known) = (model.state, model.isRefreshing, model.currentResult(from: model.state))
        }
        guard let result = known else {
            var told: [String: Any] = ["busy": false]
            switch state {
            case .notConfigured:
                told["text"] = L10n.string("calendar_tmdb_required", fallback: "The calendar uses TMDB. Turn on TMDB and add your API key in Settings → Integrations.")
                told["p"] = PhoneStreams.shared.symbol("calendar.badge.exclamationmark")
                told["does"] = ["set", L10n.string("nav_settings", fallback: "Settings")]
            case .failed(let message):
                told["text"] = short(message)
                told["p"] = PhoneStreams.shared.symbol("exclamationmark.triangle")
                told["does"] = ["again", L10n.string("calendar_retry", fallback: "Try again")]
            default:
                told["text"] = L10n.string("calendar_loading", fallback: "Loading your calendar…")
                told["busy"] = true
            }
            return say("calendar", told)
        }
        let settings = ProfileSettings.current, filter = CalendarFilter(stored: settings.string(forKey: SettingsKey.calendarFilter) ?? "")
        let hidesSpoilers = flag(SettingsKey.calendarHideSpoilers, CalendarOptions.defaultHideSpoilers), checks = flag(SettingsKey.calendarCheckAvailability, CalendarOptions.defaultCheckAvailability)
        let today = CalendarDay(date: Date()), shown = result.filtered(filter), first = Calendar.current.firstWeekday
        let sections = shown.days.filter { $0.date.isSameMonth(as: month) }
        let status = status ?? CalendarEntryStatusModel(isWatched: other.map { profile in { CalendarEntryStatusModel.isWatched($0, $1, $2, in: WatchedStore.snapshot(ofProfile: profile)) } })
        self.status = status
        status.updateWatched(for: sections.flatMap(\.entries))
        if checks { status.checkAvailability(for: shown.entries(on: day), today: today) } else { status.clearAvailability() }

        var parts: [[[String: Any]]] = [[]], size = 0
        for section in sections {
            let lines = section.entries.prefix(60).map { entry -> [String: Any] in
                let watched = status.watched[entry.id], hides = CalendarEntryRules.hidesSpoilers(entry, hideSpoilers: hidesSpoilers, watched: watched)
                var line = keep(id: entry.itemId, type: entry.itemType, name: entry.title, year: nil, rating: nil, genres: nil, picture: entry.posterURL?.absoluteString)
                if let text = hides ? CalendarFormat.spoilerFreeSubtitle(entry) : CalendarFormat.subtitle(entry) { line["s"] = short(text) }
                if let time = entry.airTime { line["h"] = CalendarFormat.time(time) }
                if let tag = CalendarFormat.tag(entry) { line["g"] = short(tag) }
                if let url = hides ? entry.posterURL : entry.stillURL ?? entry.posterURL {
                    let mark = "cal:" + PhonePlayer.mark(url.absoluteString)
                    stills[mark] = url
                    line["p"] = mark
                }
                if watched == true { line["w"] = L10n.string("calendar_watched", fallback: "Watched") }
                switch status.availability[entry.id] {
                case .available: line["a"] = L10n.string("calendar_available", fallback: "Available")
                case .checking: line["c"] = L10n.string("calendar_checking", fallback: "Checking…")
                default: break
                }
                return line
            }
            let told: [String: Any] = ["d": section.date.iso, "t": CalendarFormat.dayHeader(section.date, today: today), "l": lines]
            let length = (try? JSONSerialization.data(withJSONObject: told).count) ?? 0
            if size + length > 40_000 { parts.append([]); size = 0 }
            parts[parts.count - 1].append(told)
            size += length
        }
        for (index, part) in parts.enumerated() { say("days:\(index)", ["m": month.iso, "of": parts.count, "l": part] as [String: Any]) }

        let sources = Set(sections.flatMap { $0.entries.compactMap(\.airTimeSource) })
        var told: [String: Any] = [
            "m": month.iso, "y": CalendarFormat.year(month), "n": CalendarFormat.month(month), "now": today.iso, "day": day.iso, "busy": isRefreshing,
            "back": month.addingMonths(-1) >= result.firstDay.firstOfMonth, "on": month.addingMonths(1) <= result.lastDay.firstOfMonth,
            "names": CalendarBuilder.weekdayOrder(firstWeekday: first).map(CalendarFormat.weekdayName),
            "cells": CalendarBuilder.monthGrid(for: month, firstWeekday: first).map { $0?.iso ?? "" },
            "today": L10n.string("calendar_today", fallback: "Today"), "none": L10n.string("calendar_month_no_followed_titles", fallback: "No followed titles air this month."),
            "f": filter == .all, "ft": L10n.string("calendar_options_title", fallback: "Show in the calendar"),
            "fl": CalendarFilter.allCases.map { ["i": $0.rawValue, "n": $0.title, "on": $0 == filter] as [String: Any] } + [
                ["i": "+spoilers", "n": CalendarFormat.option(L10n.string("calendar_option_hide_spoilers", fallback: "Hide spoilers"), isOn: hidesSpoilers)],
                ["i": "+checks", "n": CalendarFormat.option(L10n.string("calendar_option_availability", fallback: "Check availability"), isOn: checks)],
            ],
            "add": L10n.string("calendar_add_to_calendar", fallback: "Add to calendar"), "again": L10n.string("calendar_refresh", fallback: "Refresh"),
        ]
        if case .loaded(_, let loadedAt) = state { told["fs"] = L10n.format("calendar_updated_at", fallback: "Updated %@", loadedAt.formatted(date: Calendar.current.isDateInToday(loadedAt) ? .omitted : .abbreviated, time: .shortened)) }
        if let credit = CalendarFormat.airTimesCredit(for: sources) { told["by"] = credit }
        if !result.skipped.isEmpty {
            told["hid"] = ["t": L10n.string("calendar_not_shown_title", fallback: "Not shown in the calendar"), "l": result.skipped.prefix(100).map { [short($0.item.name ?? $0.item.id), CalendarFormat.skipReason($0.reason)] }] as [String: Any]
        }
        say("calendar", told)
    }

    /// The buttons over the calendar, and the day that is tapped.
    func calendar(_ way: String, _ value: String, say: @escaping Say) {
        let settings = ProfileSettings.current, today = CalendarDay(date: Date())
        switch way {
        case "month":
            month = month.addingMonths(value == "-" ? -1 : 1)
            day = month.isSameMonth(as: today) ? today : month
        case "day": if let picked = CalendarBuilder.monthGrid(for: month, firstWeekday: Calendar.current.firstWeekday).compactMap({ $0 }).first(where: { $0.iso == value }) { day = picked }
        case "again":
            if let other, let almanac {
                almanac.load(for: other, refreshAll: true) { [weak self] in self?.within { if self?.last == "calendar" { self?.calendar(say) } } }
            } else { CalendarViewModel.shared.load(refreshAll: true) }
        case "show" where value == "+spoilers": settings.set(!flag(SettingsKey.calendarHideSpoilers, CalendarOptions.defaultHideSpoilers), forKey: SettingsKey.calendarHideSpoilers)
        case "show" where value == "+checks": settings.set(!flag(SettingsKey.calendarCheckAvailability, CalendarOptions.defaultCheckAvailability), forKey: SettingsKey.calendarCheckAvailability)
        case "show": if CalendarFilter(rawValue: value) != nil { settings.set(value, forKey: SettingsKey.calendarFilter) }
        default: break
        }
        calendar(say)
    }

    /// One of the menus over the library or over the catalogs in Search.
    func pick(_ menu: String, _ value: String, say: @escaping Say) {
        if let library = tabs?.library, ["sort", "group", "type", "status", "genre"].contains(menu) {
            if own != nil {
                switch menu {
                case "sort": if let sort = LibraryViewModel.SortOption(rawValue: value) { libraryLook.sort = sort }
                case "group": if let group = LibraryViewModel.GroupOption(rawValue: value) { libraryLook.group = group }
                case "type": libraryLook.type = value.isEmpty ? nil : value
                case "status": libraryLook.status = LibraryListStatus(rawValue: value)
                default: libraryLook.genre = value.isEmpty ? nil : value
                }
                return self.library(say)
            }
            switch menu {
            case "sort": if let sort = LibraryViewModel.SortOption(rawValue: value) { library.sortOption = sort }
            case "group": if let group = LibraryViewModel.GroupOption(rawValue: value) { library.groupOption = group }
            case "type": library.contentTypeFilter = value.isEmpty ? nil : value
            case "status": library.statusFilter = LibraryListStatus(rawValue: value)
            default: library.genreFilter = value.isEmpty ? nil : value
            }
            return self.library(say)
        }
        guard let discover else { return }
        switch menu {
        case "kind": if discover.typeOptions.contains(value) { discover.setType(value) }
        case "shelf": if let catalog = discover.catalogOptions.first(where: { $0.key == value }) { discover.setCatalog(catalog) }
        case "of": discover.setGenre(value.isEmpty ? nil : value)
        case "more": if let last = discover.items.last { discover.loadMoreIfNeeded(currentItem: last) }
        default: break
        }
        browse(say)
    }

    // MARK: Search

    func find(_ words: String, say: @escaping Say) {
        let model = search ?? SearchViewModel()
        model.remembersSearches = other == nil
        search = model
        searching = []
        model.objectWillChange.debounce(for: .milliseconds(150), scheduler: RunLoop.main).sink { [weak self] in self?.within { self?.found(say) } }.store(in: &searching)
        model.searchText = String(words.prefix(100))
    }

    private func found(_ say: Say) {
        let search = search ?? SearchViewModel()
        search.remembersSearches = other == nil
        self.search = search
        let settings = ProfileSettings.current
        let results = settings.bool(forKey: SettingsKey.hideUnreleased) ? search.results.filter { !ContentReleasePolicy.isUnreleased($0) } : search.results
        var told: [String: Any] = [
            "look": Self.searchLook(settings),
            "q": search.searchText, "busy": search.isLoading, "l": results.prefix(80).map { line($0) },
            "f": L10n.string("search_placeholder", fallback: "Search movies & series"), "rt": L10n.string("search_recent_title", fallback: "Recent searches"),
            "last": search.recentSearches.prefix(12).map { String($0.prefix(60)) }, "clear": L10n.string("action_clear", fallback: "Clear"),
            "kinds": [SearchContentType.all, .movie, .series].map(\.title), "types": [["m", L10n.string("type_movie", fallback: "Movie")], ["s", L10n.string("type_series", fallback: "Series")]],
            "one": L10n.string("tvos_search_result_count_one", fallback: "%d result"), "many": L10n.string("tvos_search_result_count_other", fallback: "%d results"), "n": results.count,
        ]
        if search.peopleSearchAvailable {
            told["pt"] = SearchContentType.people.title
            told["pb"] = search.isLoadingPeople
            told["pl"] = search.peopleResults.prefix(60).map { line($0) }
            told["pn"] = search.strongPeopleResults.prefix(12).map { line($0) }
            told["po"] = [
                PhoneStreams.shared.symbol("person.2.slash"), L10n.string("search_people_empty_title", fallback: "No people found"),
                L10n.format("search_people_empty_subtitle", fallback: "No actors or crew matched “%@”.", search.searchText),
            ]
        }
        if results.isEmpty, !search.isLoading {
            let reason = search.emptyStateReason ?? .noResults
            told["no"] = search.error.map { [PhoneStreams.shared.symbol("wifi.exclamationmark"), String($0.prefix(200)), ""] }
                ?? [PhoneStreams.shared.symbol(reason.icon), reason.title, reason.subtitle(for: search.searchText)]
        }
        say("found", told)
    }

    /// Settings → Layout → Search Style, as the television draws it with the keyboard that is set there.
    static func searchLook(_ settings: UserDefaults) -> String {
        let hasGridKeyboard = settings.string(forKey: "nuvio.keyboard.detectedLayout") == TVOSKeyboardLayoutMode.grid.rawValue
        switch settings.string(forKey: SettingsKey.searchStyle) {
        case "Classic": return "classic"
        case "Native": return hasGridKeyboard ? "grid" : "native"
        case "Grid": return settings.bool(forKey: SettingsKey.useTopNavigation) && !hasGridKeyboard ? "native" : "grid"
        // Its list of names stands beside the posters only under the keyboard of one row.
        default: return hasGridKeyboard ? "native" : "netflix"
        }
    }

    func forgetSearches(say: Say) {
        search?.clearRecent()
        found(say)
    }

    /// The catalogs under an empty search, where the television has them.
    private func browse(_ say: @escaping Say) {
        guard ProfileSettings.current.string(forKey: SettingsKey.discoverLocation) ?? "Search" == "Search", search?.searchText.isEmpty != false else { return say("shelves", ["off": true]) }
        let model = discover ?? DiscoverViewModel()
        if discover == nil {
            discover = model
            discovering = model.objectWillChange.debounce(for: .milliseconds(150), scheduler: RunLoop.main).sink { [weak self] in self?.within { self?.browse(say) } }
            model.loadSourcesAndInitialFeed()
        }
        var menus = [menu("kind", nil, model.typeOptions.map { ($0, model.typeTitle(for: $0), $0 == model.selectedType) })]
        if !model.catalogOptions.isEmpty { menus.append(menu("shelf", nil, model.catalogOptions.map { ($0.key, $0.catalogName, $0.key == model.selectedCatalog?.key) })) }
        if !model.genreOptions.isEmpty {
            let every: [Choice] = model.isGenreRequired ? [] : [("", L10n.string("tvos_discover_all_genres", fallback: "All Genres"), model.selectedGenre == nil)]
            menus.append(menu("of", nil, every + model.genreOptions.map { ($0, $0, $0 == model.selectedGenre) }))
        }
        say("shelves", ["busy": model.isLoading, "more": model.isLoadingMore, "menus": menus, "no": model.error ?? "", "l": model.items.prefix(300).map { line($0) }] as [String: Any])
    }

    // MARK: Settings

    var isInSettings: Bool { last == "settings" }

    private func settings(_ place: String?, _ say: Say) {
        // Its screens know only the settings of the profile that is on.
        if let own, other != nil {
            return say("sets", [
                "t": L10n.string("nav_settings", fallback: "Settings"), "a": accent, "l": [[String: Any]](),
                "no": "Settings are those of the profile that is on at the Apple TV. Open \(own.profile.name) there to change its own.",
            ] as [String: Any])
        }
        PhoneSettings.shared.show(place)
        guard place == nil else { return PhoneSettings.shared.tell(say) }
        let categories = WhatsNewSettings.visibleCategories(isDismissed: WhatsNewSettings.isDismissed())
        say("sets", [
            "t": L10n.string("nav_settings", fallback: "Settings"), "f": L10n.string("tvos_settings_search_placeholder", fallback: "Search settings"),
            "a": accent, "off": L10n.string("playback_afr_off", fallback: "Off"),
            "l": categories.map { ["i": $0.rawValue, "n": $0.title, "s": $0.subtitle, "p": PhoneStreams.shared.symbol($0.iconName)] },
        ] as [String: Any])
    }

    // MARK: A title

    private func line(_ meta: NuvioMeta, isResumable: Bool = false) -> [String: Any] {
        keep(
            id: meta.id, type: meta.type, name: meta.name, year: meta.year.map(String.init) ?? meta.releaseInfo, rating: meta.rating,
            genres: nil, picture: meta.posterUrl, isResumable: isResumable, meta: meta
        )
    }

    private func keep(
        id: String, type: String, name: String, year: String?, rating: Double?, genres: [String]?, picture: String?, isResumable: Bool = false, meta: NuvioMeta? = nil
    ) -> [String: Any] {
        let mark = PhonePlayer.mark((isResumable ? "cw:" : "") + "\(type):\(id)")
        titles[mark] = Title(id: id, type: type, picture: picture.flatMap(URL.init(string:)), name: name, isResumable: isResumable, meta: meta ?? titles[mark]?.meta, item: titles[mark]?.item)
        var line: [String: Any] = ["i": mark, "n": String(name.prefix(80)), "t": type == "movie" ? "m" : "s"]
        if let year, !year.isEmpty { line["y"] = String(year.prefix(12)) }
        if let rating, rating > 0 { line["r"] = (rating * 10).rounded() / 10 }
        if let genres = genres?.prefix(2), !genres.isEmpty { line["g"] = String(genres.joined(separator: ", ").prefix(40)) }
        return line
    }

    func knows(_ mark: String) -> Bool { titles[mark] != nil }

    /// The background of a person's page.
    private var behind: (mark: String, url: URL)?

    // MARK: Its page

    /// The television looks for the streams of a title while its page is open. The phone's waits until somebody wants them.
    private final class Page: DetailsViewModel { override func triggerStreamPreFetch(for meta: NuvioMeta) {} }

    /// The title whose page the phone shows, read by the model of the television's own page.
    private var page: (mark: String, model: Page, season: Int?)?
    private var turning: AnyCancellable?
    private enum Picture { case small(URL), wide(URL), logo(URL) }
    /// Of the page that is open: its background and logo, the episodes and the people.
    private var shown: [String: Picture] = [:]
    /// What its list of streams should open for.
    private(set) var picked: (id: String, type: String, episode: NuvioVideo?, item: ContinueWatchingItem?)?

    /// - Parameter anew: not on the way back to it, where the season stays.
    func show(_ mark: String, anew: Bool, say: @escaping Say) {
        guard let title = titles[mark], title.type != "folder" else { return }
        if page?.mark != mark {
            let model = Page(repository: CinemetaCatalogRepository())
            page = (mark, model, nil)
            shown = [:]
            turning = model.objectWillChange.debounce(for: .milliseconds(200), scheduler: RunLoop.main).sink { [weak self] in self?.within { self?.tellPage(say) } }
            model.loadDetails(id: title.id, type: title.type)
        } else if anew { page?.season = nil }
        tellPage(say)
    }

    func season(_ season: Int, say: @escaping Say) {
        page?.season = season
        tellPage(say)
    }

    /// In the library, or watched, and back again.
    func turn(_ what: String, say: @escaping Say) {
        guard let model = page?.model else { return }
        if let other, let meta = model.uiState.meta {
            if what == "lib" { LibraryStore.set(!isKept(meta, in: other), meta, ofProfile: other) } else {
                let guide = meta.isSeries ? TvDetailsPlayTargetBuilder.orderedEpisodes(meta.videos ?? []).filter { $0.season > 0 } : []
                WatchedStore.set(!isSeen(meta, guide, in: other), meta, guide.isEmpty ? [nil] : guide, ofProfile: other)
            }
        } else if what == "lib" { model.toggleWatchlist() } else { model.toggleWatched() }
        tellPage(say)
    }

    private func isKept(_ meta: NuvioMeta, in profile: String) -> Bool { LibraryStore.items(forProfileId: profile).contains { WatchedStore.sameContent($0.meta, meta) } }

    private func isSeen(_ meta: NuvioMeta, _ guide: [NuvioVideo], in profile: String) -> Bool {
        let snapshot = WatchedStore.snapshot(ofProfile: profile)
        guard !snapshot.contains(meta: meta) else { return true }
        let seen = snapshot.watchedEpisodeKeys(meta: meta), wanted = guide.filter { $0.season > 0 }
        return !wanted.isEmpty && wanted.allSatisfy { seen.contains(EpisodeSpoilerPolicy.episodeKey(for: $0)) }
    }

    private func tellPage(_ say: Say) {
        guard let (mark, model, season) = page else { return }
        let state = model.uiState
        guard let meta = state.meta else { return say("page", ["i": mark, "busy": state.isLoading]) }
        let short = { (text: String?) in String((text ?? "").prefix(80)) }
        var told: [String: Any] = [
            "i": mark, "n": short(meta.name), "t": meta.isSeries ? "s" : "m", "busy": state.isLoading,
            "lib": state.isInWatchlist, "seen": WatchedStore.isWatchedForDisplay(meta: meta),
        ]
        if let other {
            told["lib"] = isKept(meta, in: other)
            told["seen"] = isSeen(meta, meta.isSeries ? TvDetailsPlayTargetBuilder.orderedEpisodes(meta.videos ?? []) : [], in: other)
        }
        if let about = DetailsSynopsis.normalizedText(meta.description) { told["a"] = String(about.prefix(1500)) }
        if let by = DetailsCreditLine.text(for: meta, creators: DetailsCreditLine.creators(in: state.people)) { told["by"] = String(by.prefix(140)) }
        told["rates"] = rates(AddonRatingsService.detailsDisplayRatings(for: meta))
        let date = meta.isSeries ? meta.releaseInfo ?? meta.year.map(String.init) : NuvioDateDisplay.formattedDate(meta.released ?? meta.releaseInfo) ?? meta.year.map(String.init)
        told["facts"] = (Array((meta.genres ?? []).prefix(3)) + [date].compactMap { $0 }).filter { !$0.isEmpty }.map(short)
        told["box"] = [meta.certification?.trimmingCharacters(in: .whitespacesAndNewlines), meta.statusBadgeLabel].compactMap { $0 }.filter { !$0.isEmpty }.map(short)
        told["more"] = [NuvioRuntimeDisplay.formatted(meta.runtime), DetailsCountryLabel.text(for: meta.country)].compactMap { $0 }.filter { !$0.isEmpty }.map(short)
        if let url = meta.backdropUrl.flatMap(URL.init(string:)) { shown["big:" + mark] = .wide(url); told["wide"] = true }
        if let url = meta.logoUrl.flatMap(URL.init(string:)) { shown["logo:" + mark] = .logo(url); told["logo"] = true }

        let guide = meta.isSeries ? TvDetailsPlayTargetBuilder.orderedEpisodes(meta.videos ?? []) : []
        let watched: (display: Set<String>, playTarget: Set<String>)
        if let other {
            let keys = WatchedStore.snapshot(ofProfile: other).watchedEpisodeKeys(meta: meta)
            watched = (keys, keys)
        } else {
            let keys = TvDetailsEpisodeWatchedKeys(meta: meta, progressSnapshot: WatchedStore.currentSnapshot(), librarySnapshot: nil)
            watched = (keys.display, keys.playTarget)
        }
        let left: ContinueWatchingItem?
        if let other { left = ContinueWatchingStore.item(for: meta, ofProfile: other) } else {
            left = RemoteTrackingState.isProgressSourceAuthenticated
                ? TraktProgressService.currentContinueWatchingItem(for: meta) : ContinueWatchingStore.item(for: meta) ?? ContinueWatchingStore.item(for: meta.id)
        }
        let next = TvDetailsPlayTargetBuilder.makePlayTarget(episodes: guide, continueItem: left, watchedKeys: watched.playTarget)
        // Play does what it does on the television: it plays the best link where that is set, else the streams are shown.
        let settings = ProfileSettings.current
        let isDirect = settings.bool(forKey: SettingsKey.smartStreamSelection) || (own == nil && settings.bool(forKey: SettingsKey.reuseLastLink) && LastPlaybackStreamStore.load(
            metaId: meta.id, season: next.episode?.season, episode: next.episode?.episode, meta: meta, profileId: ProfileSettings.activeProfileID
        ) != nil)
        var play: [String: Any] = ["l": next.label, "can": next.isPlayable, "direct": isDirect]
        if let episode = next.episode { play["s"] = episode.season; play["e"] = episode.episode }
        if let left, left.duration > 0, left.position > 0 { play["p"] = (min(1, left.position / left.duration) * 100).rounded() / 100 }
        told["play"] = play
        if own == nil, PhoneParty.shared.isOffered { told["party"] = L10n.string("nav_watch_party", fallback: "Watch Party") }
        if let sum = WatchedEpisodeSummary.make(videos: meta.videos, watchedEpisodeKeys: watched.display), meta.isSeries { told["sum"] = [sum.watchedCount, sum.totalCount] }

        let people = state.people.isEmpty ? (meta.cast ?? []).map { TmdbPersonMetadata(name: $0, role: nil, profileURL: nil, tmdbId: nil) } : state.people
        told["cast"] = people.prefix(24).map { line($0) }
        if let films = state.collection, films.items.count > 1 { told["set"] = ["n": short(films.name), "l": films.items.prefix(16).map { line($0) }] as [String: Any] }
        told["like"] = state.moreLikeThis.prefix(16).map { line($0) }
        say("page", told)
        guard !guide.isEmpty else { return }
        var parts = PhonePlayer.season(season ?? next.episode?.season, of: meta, guide: guide, playing: nil, profile: other)
        parts["i"] = mark
        parts["list"] = (parts["list"] as? [[String: Any]] ?? []).map { line in
            guard let episode = guide.first(where: { $0.season == parts["s"] as? Int && $0.episode == line["e"] as? Int }) else { return line }
            var line = line
            if let day = NuvioDateDisplay.formattedDate(episode.released) { line["on"] = day }
            if let url = episode.thumbnail.flatMap(URL.init(string:)) {
                line["i"] = "ep:\(mark):\(episode.season):\(episode.episode)"
                shown["ep:\(mark):\(episode.season):\(episode.episode)"] = .small(url)
            }
            return line
        }
        say("parts", parts)
    }

    private func line(_ title: RelatedTitle) -> [String: Any] {
        var line = keep(id: title.id, type: title.type, name: title.name, year: title.year, rating: title.rating, genres: nil, picture: title.posterURL)
        if let caption = title.caption { line["cap"] = String(caption.prefix(60)) }
        return line
    }

    // MARK: A person

    private func line(_ person: TmdbPersonMetadata) -> [String: Any] {
        let mark = "who_" + PhonePlayer.mark("\(person.id) \(person.displayRole ?? "")")
        people[mark] = person
        return ["i": mark, "n": String(person.name.prefix(80)), "r": String((person.displayRole ?? "").prefix(80)), "p": person.profileURL?.isEmpty == false]
    }

    /// Their page, from the same places as the television's own (`PersonBrowseView`).
    func person(_ mark: String, say: @escaping Say) {
        guard let person = people[mark] else { return say("person", ["i": mark, "l": []]) }
        asking?.cancel()
        asking = Task {
            let page = person.hasAniListPage ? await AniListPeople.page(for: person) : nil
            let detail = person.hasAniListPage ? page?.detail : await TmdbSceneCastProvider().fetchPersonDetail(for: person)
            guard !Task.isCancelled else { return }
            say("person", tell(person, mark, page, detail))
        }
    }

    func tell(_ person: TmdbPersonMetadata, _ mark: String, _ page: AniListPeople.Page?, _ detail: ScenePersonDetail?) -> [String: Any] {
        let name = detail?.name ?? AniListPeople.name(for: person) ?? person.name
        let rails = page?.rails ?? PersonBrowseView.makeRails(from: detail, for: person)
        var told: [String: Any] = [
            "i": mark, "n": String(name.prefix(80)), "c": String(PersonBrowseView.category(of: person).prefix(100)), "names": person.hasAniListPage,
            "m": [page?.nativeName, detail?.birthInfo, detail?.placeOfBirth].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { String($0.prefix(100)) },
            // One message holds at most 64 KB.
            "l": rails.prefix(4).map { rail in ["t": String(rail.title.prefix(80)), "l": rail.items.prefix(240 / min(4, rails.count)).map { line($0) }] as [String: Any] },
        ]
        if rails.isEmpty { told["no"] = PersonBrowseView.emptyText(for: person, named: String(name.prefix(80))) }
        if let about = detail?.biography, !about.isEmpty { told["a"] = String(about.prefix(1500)) }
        if let url = detail?.profileURL ?? AniListPeople.portrait(for: person) ?? person.profileURL.flatMap(URL.init(string:)) { stills["face:" + mark] = url; told["p"] = true }
        let credits = detail?.credits(for: person.credit)
        if let url = page?.backdropURL ?? credits?.movies.lazy.compactMap(\.backdropURL).first ?? credits?.series.lazy.compactMap(\.backdropURL).first {
            behind = ("big:" + mark, url)
            told["wide"] = true
        }
        return told
    }

    /// Opens the list of streams on the television. The phone gets it from there and picks one of it.
    func streams(_ mark: String, season: Int?, episode: Int?, fromStart: Bool = false) {
        guard let title = titles[mark] else { return }
        let wanted = page?.mark == mark ? page?.model.uiState.meta?.videos?.first { $0.season == season && $0.episode == episode } : nil
        guard episode == nil || wanted != nil else { return }
        // Straight from a card of Continue Watching: its episode, and later where it was left.
        let item = episode == nil ? title.item : nil
        if let own {
            let whole = (page?.mark == mark ? page?.model.uiState.meta : nil) ?? meta(of: title)
            return own.find(whole, item.map(ContentView.manualPlaybackEpisode(for:)) ?? wanted, fromStart: fromStart)
        }
        picked = (title.id, title.type, item.map(ContentView.manualPlaybackEpisode(for:)) ?? wanted, item)
        go("place", ["streams": title.id])
    }

    /// The phone looks at something else now, so nobody needs the list behind the video.
    func leaveStreams() {
        if let own { return own.leaveList() }
        guard PhoneRemote.shared.video.choice?.isBehindVideo == true else { return }
        go("place", ["leave": "streams"])
    }

    /// Each picture a message of its own. A large one comes in pieces.
    func pictures(_ marks: [String], each: @escaping @MainActor ([String: Any]) -> Void) {
        let wanted = marks.prefix(24).compactMap { mark in picture(mark).map { (mark, $0) } }
        // Four at a time: one slow server doesn't hold up the others, and the presses still get through.
        for lane in 0..<4 {
            Task {
                for (index, (mark, picture)) in wanted.enumerated() where index % 4 == lane {
                    switch picture {
                    case .small(let url):
                        if let made = await PhonePlayer.small(url, side: 400) { each(["id": mark, "src": "data:image/jpeg;base64," + made.base64EncodedString()]) }
                    case .logo(let url):
                        if let made = await Self.logo(url) { each(["id": mark, "src": "data:image/png;base64," + made.base64EncodedString()]) }
                    case .wide(let url):
                        guard let made = await Self.wide(url) else { continue }
                        let text = Array(("data:image/jpeg;base64," + made.base64EncodedString()).utf8), size = 48_000, count = (text.count + size - 1) / size
                        for part in 0..<count { each(["id": mark, "src": String(decoding: text[(part * size)..<min(text.count, (part + 1) * size)], as: UTF8.self), "p": part, "of": count]) }
                    }
                }
            }
        }
    }

    private func picture(_ mark: String) -> Picture? {
        if let picture = shown[mark] ?? titles[mark]?.picture.map(Picture.small) ?? stills[mark].map(Picture.small)
            ?? PhoneDownloads.pictures[mark].map({ $0.isLogo ? .logo($0.url) : .small($0.url) }) ?? PhoneParty.shared.pictures[mark].map(Picture.small) { return picture }
        if let person = people[mark] { return person.profileURL.flatMap(URL.init(string:)).map(Picture.small) }
        if let behind, behind.mark == mark { return .wide(behind.url) }
        if mark == "big:party" { return PhoneParty.shared.background.map(Picture.wide) }
        // Those of a card on Home: the large one, its logo, and the wide one of the card itself.
        guard let colon = mark.firstIndex(of: ":"), let title = titles[String(mark[mark.index(after: colon)...])], let meta = title.meta else { return nil }
        let wide = meta.backdropUrl.flatMap(URL.init(string:))
        switch mark[..<colon] {
        case "big": return wide.map(Picture.wide)
        case "logo": return meta.logoUrl.flatMap(URL.init(string:)).map(Picture.logo)
        case "land":
            let still = flag(SettingsKey.continueWatchingEpisodeThumbnails, true) ? title.item?.episodeArtworkURL.flatMap(URL.init(string:)) : nil
            return (still ?? wide ?? title.picture).map(Picture.small)
        default: return nil
        }
    }

    /// The background of its page, sharp enough for a tablet.
    private nonisolated static func wide(_ url: URL) async -> Data? {
        guard let image = await PhonePlayer.image(url, side: 1600) else { return nil }
        return [0.65, 0.45, 0.3].lazy.compactMap { image.jpegData(compressionQuality: $0) }.first { $0.count < 220_000 }
    }

    /// The logo keeps what is transparent in it.
    private nonisolated static func logo(_ url: URL) async -> Data? {
        for side in [600, 420, 280, 180] {
            if let data = await PhonePlayer.image(url, side: side)?.pngData(), data.count < 44_000 { return data }
        }
        return nil
    }

    // MARK: A card that is held

    /// A row of Home, by its id, is to be loaded anew.
    static let refreshRow = Notification.Name("nuvio.tv.phoneRemote.refreshRow")
    private var holding: Task<Void, Never>?

    private func meta(of title: Title) -> NuvioMeta {
        title.meta ?? NuvioMeta(id: title.id, name: title.name, posterUrl: title.picture?.absoluteString, type: title.type)
    }

    /// The menu that the television has for the same card (`TitleActionsMenuContent`), in its words and its order.
    /// - Parameter page: Library knows what was watched by its own source, a row of Home can be loaded anew.
    func hold(_ mark: String, on page: String, say: @escaping Say) {
        guard let title = titles[mark], title.type != "folder" else { return }
        let meta = meta(of: title), item = title.item, symbol = PhoneStreams.shared.symbol
        let context = page == "library" && own == nil ? LibraryWatchedContext.currentScope() : nil
        func tell(_ anime: AnimeFind.Targets?, guide: NuvioMeta?) {
            var lines: [[String: Any]] = [["i": "title", "n": L10n.string("action_go_to_details", fallback: "Go to details"), "p": symbol("info.circle")]]
            func find(_ id: String?, _ name: String, _ picture: String) {
                guard let id else { return }
                lines.append(["i": "title", "n": name, "p": picture, "x": keep(id: id, type: meta.type, name: meta.name, year: nil, rating: nil, genres: nil, picture: meta.posterUrl)])
            }
            find(anime?.aniList, L10n.string("action_find_on_anilist", fallback: "Find on AniList"), URL(string: AniListMetaBuilder.ratingIcon).map(PhoneStreams.shared.logo) ?? symbol("magnifyingglass"))
            find(anime?.mal, L10n.string("action_find_on_mal", fallback: "Find on MyAnimeList"), PhoneStreams.shared.asset(MALEpisodeRatings.assetName, isGlyph: false))
            find(anime?.kitsu, L10n.string("action_find_on_kitsu", fallback: "Find on Kitsu"), PhoneStreams.shared.asset("rating_kitsu", isGlyph: false))
            if own == nil, meta.isSeries, EpisodeNoticeChoices.isOffered {
                lines.append(EpisodeNoticeChoices.isOn(for: meta)
                    ? ["i": "quiet", "n": L10n.string("action_episode_notices_off", fallback: "Stop episode alerts"), "p": symbol("bell.slash")]
                    : ["i": "bell", "n": L10n.string("action_episode_notices_on", fallback: "Get episode alerts"), "p": symbol("bell")])
            }
            if let item {
                lines.append(["i": "streams", "n": L10n.string("action_play_manually", fallback: "Play manually"), "p": symbol("play.fill")])
                if !item.isUpNextEntry { lines.append(["i": "again", "n": L10n.string("action_start_from_beginning", fallback: "Start from beginning"), "p": symbol("arrow.counterclockwise")]) }
                lines.append(["i": "gone", "n": L10n.string("action_remove", fallback: "Remove"), "p": symbol("trash"), "red": true])
            } else {
                let isWatched = context.map { WatchedStore.isWatchedForLibrary(meta: guide ?? meta, source: $0.source, profileId: $0.profileId) } ?? other.map { isSeen(meta, [], in: $0) } ?? WatchedStore.contains(meta: meta)
                var seen: [String: Any] = isWatched
                    ? ["i": "unseen", "n": L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched"), "p": symbol("eye.slash")]
                    : ["i": "seen", "n": L10n.string("details_mark_as_watched", fallback: "Mark as watched"), "p": symbol("eye")]
                // The episodes it depends on aren't known yet.
                if context != nil, meta.isSeries, guide == nil { seen["off"] = true }
                lines.append(seen)
                if page.hasPrefix("row:"), rows[String(page.dropFirst(4))] != nil {
                    lines.append(["i": "fresh", "n": L10n.string("action_refresh_catalog", fallback: "Refresh Catalog"), "p": symbol("arrow.clockwise")])
                }
                lines.append(other.map { isKept(meta, in: $0) } ?? SelectedLibraryService.isInLibrary(meta: meta)
                    ? ["i": "out", "n": L10n.string("action_remove", fallback: "Remove"), "p": symbol("trash"), "red": true]
                    : ["i": "in", "n": L10n.string("action_add_to_library", fallback: "Add to library"), "p": symbol("plus")])
            }
            say("held", ["i": mark, "t": String(meta.name.prefix(80)), "l": lines] as [String: Any])
        }
        holding?.cancel()
        let hasGuide = context == nil || !meta.isSeries || meta.videos?.isEmpty == false
        tell(nil, guide: hasGuide ? meta : nil)
        holding = Task {
            async let targets = AnimeFind.targets(for: meta)
            let guide = hasGuide ? meta : await CatalogWatchedMetadataCache.shared.fullSeriesMetadata(metaId: meta.id, type: meta.type, preview: meta)
            let anime = await targets
            guard !Task.isCancelled, anime != nil || !hasGuide && guide != nil else { return }
            tell(anime, guide: guide)
        }
    }

    /// One line of that menu. What leads to another page of the phone it opens itself.
    func act(_ line: String, on mark: String, page: String) {
        guard let title = titles[mark], title.type != "folder" else { return }
        let meta = meta(of: title)
        if let own {
            switch line {
            case "gone":
                ContinueWatchingStore.remove(metaId: meta.id, ofProfile: own.profile.id)
                return
            case "seen" where other != nil, "unseen" where other != nil: return WatchedStore.set(line == "seen", meta, [nil], ofProfile: own.profile.id)
            case "in" where other != nil, "out" where other != nil: return LibraryStore.set(line == "in", meta, ofProfile: own.profile.id)
            default: break
            }
        }
        switch line {
        case "bell", "quiet": Task { await EpisodeNoticeChoices.set(line == "bell", for: meta) }
        case "seen", "unseen":
            guard page == "library" else { return TitleActions.setWatched(line == "seen", meta) }
            guard let context = LibraryWatchedContext.currentScope().recaptureForCurrentAction() else { return }
            Task { await TitleActions.setWatched(line == "seen", meta, in: context) }
        case "in", "out":
            // It may have changed on the television since the menu was opened.
            if SelectedLibraryService.isInLibrary(meta: meta) != (line == "in") { TitleActions.setInLibrary(line == "in", meta) }
        case "fresh" where house != nil:
            if let other { house?.load(for: other, anew: true) {} }
        case "fresh": NotificationCenter.default.post(name: Self.refreshRow, object: rows[String(page.dropFirst(4))])
        case "again", "gone": if title.item != nil { go("place", [line: title.id]) }
        default: break
        }
    }

    // MARK: Opened on the television

    func open(_ mark: String, plays: Bool) {
        guard let title = titles[mark] else { return }
        if title.isResumable, plays { return go("place", ["resume": title.id]) }
        go("title", ["type": title.type, "id": title.id, "play": plays ? "1" : nil])
    }

    /// A tab, a row of Home in full, a folder or a setting.
    func open(place: String, _ mark: String) {
        switch place {
        case "tab": go("place", ["tab": mark])
        case "row": go("place", ["row": rows[mark]])
        case "settings": go("place", ["category": mark])
        case "download", "party": go("place", [place: mark])
        default: break
        }
    }

    func open(_ setting: SettingsSearchEntry) { go("place", ["setting": setting.id]) }

    private func go(_ host: String, _ items: [String: String?]) {
        var link = URLComponents()
        link.scheme = "nuvio"
        link.host = host
        link.queryItems = items.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        guard link.queryItems?.isEmpty == false else { return }
        VoiceInbox.shared.link = link.url
    }
}
