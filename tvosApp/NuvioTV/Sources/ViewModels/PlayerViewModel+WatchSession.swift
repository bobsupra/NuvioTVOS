import Foundation

extension PlayerViewModel {
    func beginWatchSessionRecordingIfTrackable(meta: NuvioMeta, isStandalone: Bool) {
        guard !isStandalone else {
            watchSessionRecorder.flush()
            return
        }

        let isLive = isLiveStream
        let kind: WatchSessionKind
        if isLive {
            kind = .liveTV
        } else if meta.isSeries {
            kind = .series
        } else {
            kind = .movie
        }

        let liveChannel = isLive ? IPTVLivePlaybackBridge.shared.currentChannel : nil
        let genres: [String]
        if let metaGenres = meta.genres, !metaGenres.isEmpty {
            genres = metaGenres
        } else if let group = liveChannel?.group.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
            genres = [group]
        } else {
            genres = []
        }

        let episodeTitle: String? = isLive
            ? currentLiveProgrammeTitle()
            : currentEpisodeVideo?.title
        let season: Int? = isLive ? nil : (currentEpisodeVideo?.season ?? activeEpisodeNumbers?.season)
        let episode: Int? = isLive ? nil : (currentEpisodeVideo?.episode ?? activeEpisodeNumbers?.episode)
        let posterUrl = meta.posterUrl ?? liveChannel?.logoURL?.absoluteString
        let backgroundUrl = meta.backgroundUrl ?? meta.landscapePosterUrl
        let durationSeconds: Double
        if isLive {
            durationSeconds = 0
        } else if time.duration > 0 {
            durationSeconds = time.duration
        } else if clock.duration > 0 {
            durationSeconds = clock.duration
        } else if let mins = TopShelfEntry.runtimeMinutes(meta.runtime) {
            durationSeconds = Double(mins) * 60.0
        } else {
            durationSeconds = 0
        }

        let descriptor = ActiveWatchSessionRecorder.Descriptor(
            kind: kind,
            contentId: meta.id,
            title: meta.name,
            episodeTitle: episodeTitle,
            season: season,
            episode: episode,
            genres: genres,
            posterUrl: posterUrl,
            backgroundUrl: backgroundUrl,
            year: meta.year,
            durationSeconds: durationSeconds,
            profileId: WatchedStore.activeProfileId
        )
        watchSessionRecorder.beginSession(descriptor, isPlaying: status == .playing)
    }

    func updateWatchSessionProgress() {
        guard watchSessionRecorder.hasActiveSession else { return }
        let duration = time.duration > 0 ? time.duration : clock.duration
        watchSessionRecorder.updateProgress(
            playbackPosition: time.current,
            durationSeconds: duration > 0 ? duration : nil,
            isPlaying: status == .playing,
            liveProgrammeTitle: isLiveStream ? currentLiveProgrammeTitle() : nil
        )
    }

    func currentLiveProgrammeTitle(at now: Date = Date()) -> String? {
        let programmes: [IPTVProgramme]
        if !liveProgrammes.isEmpty {
            programmes = liveProgrammes
        } else if let channel = IPTVLivePlaybackBridge.shared.currentChannel {
            programmes = IPTVLivePlaybackBridge.shared.programmes(for: channel)
        } else {
            return nil
        }
        return programmes.first(where: { $0.start <= now && $0.end > now })?.title
    }
}
