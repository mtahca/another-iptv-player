import AVFoundation
import SwiftUI
import UIKit
import GRDB

private enum PlayerControl: Hashable {
    case surface
    case favorite
    case categoryList
    case channelList
    case previous
    case next
    case epgMatch
    case stats
    case settings
    case scrubber
    case errorRetry
    case errorNext
}

/// Metadata needed to upsert a `DBWatchHistory` row for the currently playing
/// item. Attach to each `PlayableItem` so queue items (e.g. live channels or
/// series episodes) carry their own history identity across prev/next navigation.
struct WatchHistoryTags: Equatable, Hashable {
    let playlistId: UUID
    let streamId: String
    let type: String // "live" | "vod" | "series"
    let seriesId: String?
    let title: String
    let secondaryTitle: String?
    let imageURL: String?
    let containerExtension: String?
}

struct PlayableItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let title: String
    var historyTags: WatchHistoryTags? = nil
    /// Last saved position in milliseconds. Applied once per item when the
    /// player reports a non-zero duration (so the seek lands on a real timeline).
    var resumeTimeMs: Int? = nil
}

struct PlayerView: View {
    @StateObject private var playerA = MPVPlayer()
    @StateObject private var playerB = MPVPlayer()
    @State private var activeSlot: Int = 0

    @AppStorage("tv_preload_next_channel") private var preloadNextChannel: Bool = true
    @AppStorage("tv_auto_skip_broken_channels") private var autoSkipBrokenChannels: Bool = true

    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var epgMappingStore = TVEPGMappingStore.shared
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var items: [PlayableItem]
    @State private var currentIndex: Int
    @State private var activeCategoryId: String?
    /// When the user picks a different category from `LiveCategoryDrawer`, we preview its
    /// channels in `LiveChannelDrawer` without interrupting current playback until they
    /// select a channel from that category.
    @State private var drawerCategoryId: String?
    @State private var drawerItems: [PlayableItem]?

    @State private var controlsVisible = false
    @State private var zapperBannerVisible = false
    @State private var hideTask: Task<Void, Never>?
    @State private var zapperHideTask: Task<Void, Never>?
    @State private var preloadTask: Task<Void, Never>?
    @State private var preloadedIndex: Int?
    @State private var preloadPausedByAuthLimit = false
    @State private var zapDirection: Int = 1
    @State private var brokenIndices: Set<Int> = []
    @State private var consecutiveAutoSkips: Int = 0
    @State private var standbySkipAttempts: Int = 0

    @State private var showDebug = false
    @State private var showSettings = false
    @State private var showChannelList = false
    @State private var showCategoryList = false
    @State private var epgMappingTarget: EPGChannelMappingTarget?
    @State private var hasAppliedTrackPreferences = false

    @State private var saveHistoryTimer: Timer?

    @FocusState private var focusedControl: PlayerControl?

    private var player: MPVPlayer { activeSlot == 0 ? playerA : playerB }
    private var standbyPlayer: MPVPlayer { activeSlot == 0 ? playerB : playerA }
    private var isPreloadReady: Bool {
        isLiveStream && preloadNextChannel && preloadedIndex != nil && standbyPlayer.hasRenderedVideo && standbyPlayer.playbackError == nil
    }

    private let isInteractive: Bool
    private let onMinimizeToMenu: (() -> Void)?
    private let onClosePlayer: (() -> Void)?

    init(
        items: [PlayableItem],
        startIndex: Int = 0,
        activeCategoryId: String? = nil,
        isInteractive: Bool = true,
        onMinimizeToMenu: (() -> Void)? = nil,
        onClosePlayer: (() -> Void)? = nil
    ) {
        precondition(!items.isEmpty, "PlayerView requires at least one item")
        self._items = State(initialValue: items)
        self._currentIndex = State(initialValue: max(0, min(startIndex, items.count - 1)))
        self._activeCategoryId = State(initialValue: activeCategoryId)
        self.isInteractive = isInteractive
        self.onMinimizeToMenu = onMinimizeToMenu
        self.onClosePlayer = onClosePlayer
    }

    init(url: URL, title: String?) {
        self._items = State(initialValue: [PlayableItem(url: url, title: title ?? "")])
        self._currentIndex = State(initialValue: 0)
        self._activeCategoryId = State(initialValue: nil)
        self.isInteractive = true
        self.onMinimizeToMenu = nil
        self.onClosePlayer = nil
    }

    init(url: URL, title: String?, historyTags: WatchHistoryTags?, resumeTimeMs: Int? = nil) {
        self._items = State(initialValue: [PlayableItem(url: url, title: title ?? "",
                                                        historyTags: historyTags, resumeTimeMs: resumeTimeMs)])
        self._currentIndex = State(initialValue: 0)
        self._activeCategoryId = State(initialValue: nil)
        self.isInteractive = true
        self.onMinimizeToMenu = nil
        self.onClosePlayer = nil
    }

    private var currentItem: PlayableItem { items[currentIndex] }
    private var isLiveStream: Bool { currentItem.historyTags?.type == "live" }
    private var currentLiveStreamId: Int? {
        guard isLiveStream, let raw = currentItem.historyTags?.streamId else { return nil }
        return Int(raw)
    }
    private var isCurrentFavorite: Bool {
        guard let sid = currentLiveStreamId else { return false }
        return favoritesStore.isFavorite(streamId: sid, type: "live")
    }
    private var currentEPG: TVEPGSnapshot? {
        let _ = epgMappingStore.version
        let _ = epgService.xmltvVersion
        guard let sid = currentLiveStreamId else { return nil }
        return epgService.snapshot(for: sid)
    }
    private var canGoPrevious: Bool { isLiveStream ? items.count > 1 : currentIndex > 0 }
    private var canGoNext: Bool { isLiveStream ? items.count > 1 : currentIndex < items.count - 1 }
    private var hasMultipleItems: Bool { items.count > 1 }
    private var hasLiveCategories: Bool {
        isLiveStream && (!contentStore.liveCategories.isEmpty || !contentStore.liveStreams.isEmpty)
    }
    private var canMatchEPG: Bool {
        epgService.activePlaylist?.kind == .xtream || epgService.hasCustomXMLTVConfigured
    }

    private let autoHideSeconds: UInt64 = 5
    private let zapperHideSeconds: UInt64 = 4
    private let seekStepSeconds: TimeInterval = 10

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZStack {
                MPVVideoSurfaceView(
                    player: playerA,
                    streamFPS: playerA.streamFPS,
                    videoWidth: playerA.videoWidth,
                    videoHeight: playerA.videoHeight,
                    isActiveDisplay: activeSlot == 0
                )
                .ignoresSafeArea()
                .zIndex(activeSlot == 0 ? 2 : 1)

                if isLiveStream && (preloadNextChannel || activeSlot == 1) {
                    MPVVideoSurfaceView(
                        player: playerB,
                        streamFPS: playerB.streamFPS,
                        videoWidth: playerB.videoWidth,
                        videoHeight: playerB.videoHeight,
                        isActiveDisplay: activeSlot == 1
                    )
                    .ignoresSafeArea()
                    .zIndex(activeSlot == 1 ? 2 : 1)
                }
            }
            .ignoresSafeArea()

            // Fullscreen Siri Remote focus receiver (clickpad + touch surface swipes).
            // Active only when fullscreen interactive and no overlay/drawer/modal/error is open.
            if isInteractive && !controlsVisible && !showChannelList && !showCategoryList && !showSettings && epgMappingTarget == nil && player.playbackError == nil {
                Color.clear
                    .contentShape(Rectangle())
                    .focusable(true)
                    .focused($focusedControl, equals: .surface)
                    .onMoveCommand { direction in
                        handleFullscreenMove(direction)
                    }
                    .onTapGesture {
                        handleFullscreenSelect()
                    }
            }

            if isInteractive && player.isConnecting && player.playbackError == nil && !showChannelList && !showCategoryList {
                connectingBadge
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if isInteractive, let playbackError = player.playbackError, !showChannelList && !showCategoryList {
                errorOverlay(playbackError)
                    .transition(.opacity)
            }

            // Lightweight live channel zapper HUD (shown briefly when zapping Up/Down)
            if isInteractive && isLiveStream && zapperBannerVisible && !controlsVisible && !showChannelList && !showCategoryList {
                liveZapperBanner
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            if isInteractive && controlsVisible && !showChannelList && !showCategoryList {
                controlsOverlay
                    .transition(.opacity)
            }

            if isInteractive && showCategoryList {
                LiveCategoryDrawer(
                    activeCategoryId: drawerCategoryId ?? activeCategoryId,
                    onSelectCategory: { categoryId in
                        openChannelsForCategory(categoryId)
                    },
                    onOpenMainMenu: onMinimizeToMenu != nil ? {
                        showCategoryList = false
                        onMinimizeToMenu?()
                    } : nil,
                    onClose: {
                        showCategoryList = false
                        restoreFullscreenFocus()
                    }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            if isInteractive && showChannelList {
                let displayItems = drawerItems ?? items
                let displayCategoryTitle = categoryTitle(for: drawerCategoryId ?? activeCategoryId)
                let matchingIndex: Int = {
                    if let currentSid = currentItem.historyTags?.streamId,
                       let idx = displayItems.firstIndex(where: { $0.historyTags?.streamId == currentSid }) {
                        return idx
                    }
                    return drawerItems == nil ? currentIndex : 0
                }()

                LiveChannelDrawer(
                    title: displayCategoryTitle,
                    items: displayItems,
                    currentIndex: matchingIndex,
                    isCurrentPlayingQueue: drawerItems == nil,
                    onSelect: { idx in
                        showChannelList = false
                        if let newItems = drawerItems {
                            stopStandbyPreload()
                            brokenIndices.removeAll()
                            consecutiveAutoSkips = 0
                            items = newItems
                            activeCategoryId = drawerCategoryId
                            drawerItems = nil
                            drawerCategoryId = nil
                            load(index: idx, showFullControls: false, allowInstantSwap: false)
                        } else if idx != currentIndex {
                            consecutiveAutoSkips = 0
                            brokenIndices.remove(idx)
                            load(index: idx, showFullControls: false, allowInstantSwap: true)
                        } else {
                            restoreFullscreenFocus()
                        }
                    },
                    onToggleFavorite: { item in
                        toggleFavorite(for: item)
                    },
                    onMatchEPG: canMatchEPG ? { item in
                        guard let raw = item.historyTags?.streamId, let sid = Int(raw) else { return }
                        showChannelList = false
                        epgMappingTarget = EPGChannelMappingTarget(
                            streamId: sid,
                            channelName: item.title,
                            logoURL: item.historyTags?.imageURL.flatMap(URL.init(string:))
                        )
                    } : nil,
                    onOpenCategories: hasLiveCategories ? {
                        showChannelList = false
                        showCategoryList = true
                    } : nil,
                    onClose: {
                        showChannelList = false
                        drawerItems = nil
                        drawerCategoryId = nil
                        restoreFullscreenFocus()
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: controlsVisible)
        .animation(.easeInOut(duration: 0.22), value: zapperBannerVisible)
        .animation(.easeInOut(duration: 0.22), value: showChannelList)
        .animation(.easeInOut(duration: 0.22), value: showCategoryList)
        .fullScreenCover(isPresented: $showSettings, onDismiss: {
            if controlsVisible {
                focusedControl = .settings
                presentControls()
            } else {
                restoreFullscreenFocus()
            }
        }) {
            SettingsPanel(
                player: player,
                showDebug: $showDebug,
                onClose: { showSettings = false }
            )
        }
        .fullScreenCover(item: $epgMappingTarget, onDismiss: {
            if controlsVisible {
                focusedControl = .epgMatch
                presentControls()
            } else {
                restoreFullscreenFocus()
            }
        }) { target in
            EPGChannelMappingSheet(target: target) {
                epgMappingTarget = nil
            }
        }
        .onAppear {
            if onClosePlayer == nil {
                // Standalone VOD/Series player stops any background Live TV stream first.
                TVPlaybackCoordinator.shared.stopLive()
            } else {
                TVPlaybackCoordinator.shared.updateNowPlaying(item: currentItem)
            }
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.load(currentItem.url, startAt: resumeStartSeconds(for: currentItem), isLive: isLiveStream)
            prefetchEPGAroundCurrent()
            startSaveHistoryTimer()
            if isLiveStream {
                controlsVisible = false
                if isInteractive {
                    showZapperBanner()
                    restoreFullscreenFocus()
                }
            } else {
                presentControls()
            }
        }
        .onDisappear {
            hideTask?.cancel()
            zapperHideTask?.cancel()
            preloadTask?.cancel()
            playerA.stop()
            playerB.stop()
            saveHistoryTimer?.invalidate()
            saveHistoryTimer = nil
            saveWatchHistory()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: isInteractive) { _, active in
            if active {
                showZapperBanner()
                restoreFullscreenFocus()
                scheduleNextChannelPreload()
            } else {
                hideTask?.cancel()
                zapperHideTask?.cancel()
                stopStandbyPreload()
                controlsVisible = false
                zapperBannerVisible = false
                showCategoryList = false
                showChannelList = false
                focusedControl = nil
            }
        }
        .onChange(of: preloadNextChannel) { _, enabled in
            if !enabled {
                stopStandbyPreload()
            } else if isInteractive && isLiveStream && player.hasRenderedVideo {
                preloadPausedByAuthLimit = false
                scheduleNextChannelPreload()
            }
        }
        .onPlayPauseCommand {
            guard isInteractive else { return }
            player.togglePause()
            presentControls()
        }
        .onExitCommand {
            guard isInteractive else { return }
            if showChannelList {
                showChannelList = false
                drawerItems = nil
                drawerCategoryId = nil
                restoreFullscreenFocus()
            } else if showCategoryList {
                showCategoryList = false
                restoreFullscreenFocus()
            } else if controlsVisible {
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
                hideTask?.cancel()
                restoreFullscreenFocus()
            } else if zapperBannerVisible {
                zapperHideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { zapperBannerVisible = false }
                restoreFullscreenFocus()
            } else if let onClosePlayer {
                onClosePlayer()
            } else {
                dismiss()
            }
        }
        .onChange(of: player.isPaused) { _, paused in
            if paused {
                hideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = true }
            } else if controlsVisible {
                scheduleAutoHide()
            }
        }
        .onChange(of: focusedControl) { _, newValue in
            if controlsVisible && newValue != nil && newValue != .surface {
                scheduleAutoHide()
            }
        }
        .onChange(of: player.audioTracks) { _, _ in
            applyTrackPreferencesIfNeeded()
        }
        .onChange(of: player.subtitleTracks) { _, _ in
            applyTrackPreferencesIfNeeded()
        }
        .onChange(of: player.hasRenderedVideo) { _, rendered in
            if rendered {
                consecutiveAutoSkips = 0
                brokenIndices.remove(currentIndex)
                scheduleNextChannelPreload()
            }
        }
        .onChange(of: player.playbackError) { _, err in
            guard let err else { return }
            handleActivePlaybackError(err)
        }
        .onChange(of: standbyPlayer.playbackError) { _, err in
            guard let err else { return }
            handleStandbyPlaybackError(err)
        }
    }

    // MARK: - Siri Remote (Touchpad + Clickpad) Fullscreen Handling

    private func handleFullscreenMove(_ direction: MoveCommandDirection) {
        if isLiveStream {
            switch direction {
            case .up:
                if canGoNext {
                    playNext(showFullControls: false)
                } else {
                    showZapperBanner()
                }
            case .down:
                if canGoPrevious {
                    playPrevious(showFullControls: false)
                } else {
                    showZapperBanner()
                }
            case .right:
                // Right arrow -> Selected category's channel list
                if hasMultipleItems || hasLiveCategories {
                    zapperHideTask?.cancel()
                    zapperBannerVisible = false
                    drawerItems = nil
                    drawerCategoryId = nil
                    showChannelList = true
                } else {
                    presentControls()
                }
            case .left:
                // Left arrow -> Category list drawer
                if hasLiveCategories {
                    zapperHideTask?.cancel()
                    zapperBannerVisible = false
                    showCategoryList = true
                } else if hasMultipleItems {
                    zapperHideTask?.cancel()
                    zapperBannerVisible = false
                    showChannelList = true
                } else {
                    presentControls()
                }
            @unknown default:
                break
            }
        } else {
            switch direction {
            case .left:
                stepSeek(-seekStepSeconds)
            case .right:
                stepSeek(+seekStepSeconds)
            case .up, .down:
                presentControls()
            @unknown default:
                break
            }
        }
    }

    private func handleFullscreenSelect() {
        if isLiveStream {
            // Single OK tap immediately reveals BOTH bottom channel/EPG info card AND top-right action icons.
            presentControls()
        } else {
            player.togglePause()
            presentControls()
        }
    }

    private func toggleFavorite(for item: PlayableItem) {
        guard let tags = item.historyTags,
              tags.type == "live",
              let sid = Int(tags.streamId) else { return }
        favoritesStore.toggle(
            playlistId: tags.playlistId,
            streamId: sid,
            type: "live",
            title: item.title
        )
    }

    private func categoryTitle(for categoryId: String?) -> String {
        guard let categoryId else { return L("tv.player.channel_list") }
        if categoryId == LiveTVTabView.favoritesCategoryId {
            return L("favorites.title")
        }
        if categoryId == LiveTVTabView.allCategoryId {
            return L("category.all_live")
        }
        return contentStore.liveCategories.first(where: { $0.id == categoryId })?.name ?? L("tv.player.channel_list")
    }

    private func openChannelsForCategory(_ categoryId: String) {
        guard let playlist = epgService.activePlaylist else {
            showCategoryList = false
            showChannelList = true
            return
        }
        let streams: [DBLiveStream]
        if categoryId == LiveTVTabView.favoritesCategoryId {
            streams = contentStore.liveStreams
                .filter { favoritesStore.liveIds.contains($0.stream.streamId) }
                .map(\.stream)
        } else if categoryId == LiveTVTabView.allCategoryId {
            streams = contentStore.liveStreams.map(\.stream)
        } else {
            streams = (contentStore.liveStreamsByCategoryId[categoryId] ?? []).map(\.stream)
        }

        let built: [PlayableItem] = streams.compactMap { stream in
            guard let url = XtreamURLBuilder.liveStream(playlist: playlist, stream: stream) else { return nil }
            let tags = WatchHistoryTags(
                playlistId: playlist.id,
                streamId: String(stream.streamId),
                type: "live",
                seriesId: nil,
                title: stream.name,
                secondaryTitle: nil,
                imageURL: stream.streamIcon,
                containerExtension: nil
            )
            return PlayableItem(url: url, title: stream.name, historyTags: tags, resumeTimeMs: nil)
        }

        showCategoryList = false
        guard !built.isEmpty else {
            if categoryId == LiveTVTabView.favoritesCategoryId {
                TVToastCenter.shared.show(icon: "heart", message: L("favorites.empty.live"), accentPink: true)
            }
            restoreFullscreenFocus()
            return
        }
        if categoryId == activeCategoryId {
            drawerItems = nil
            drawerCategoryId = nil
        } else {
            drawerItems = built
            drawerCategoryId = categoryId
        }
        showChannelList = true
    }

    private func restoreFullscreenFocus() {
        DispatchQueue.main.async {
            if !controlsVisible && !showChannelList && !showCategoryList && !showSettings && epgMappingTarget == nil {
                focusedControl = .surface
            }
        }
    }

    // MARK: - Track preferences

    private func applyTrackPreferencesIfNeeded() {
        guard !hasAppliedTrackPreferences else { return }
        guard !player.audioTracks.isEmpty || !player.subtitleTracks.isEmpty else { return }
        hasAppliedTrackPreferences = true

        let prefs = TrackPreferenceStore.load()
        if let audio = TrackPreferenceStore.pickAudio(from: player.audioTracks, prefs: prefs) {
            player.selectTrack(kind: .audio, id: audio.id)
        }
        if let video = TrackPreferenceStore.pickVideo(from: player.videoTracks, prefs: prefs) {
            player.selectTrack(kind: .video, id: video.id)
        }
        switch TrackPreferenceStore.pickSubtitle(from: player.subtitleTracks, prefs: prefs) {
        case .disabled:
            player.selectTrack(kind: .sub, id: 0)
        case .track(let sub):
            player.selectTrack(kind: .sub, id: sub.id)
        case .noPreference:
            break
        }
    }

    // MARK: - Queue navigation, Dual-Deck Preloading & Auto-Skip

    private func nextCandidateIndex(from baseIndex: Int, direction: Int) -> Int {
        guard items.count > 1 else { return baseIndex }
        let step = direction >= 0 ? 1 : -1
        if isLiveStream && autoSkipBrokenChannels && !brokenIndices.isEmpty {
            for offset in 1...items.count {
                let candidate = (baseIndex + step * offset + items.count * 2) % items.count
                if !brokenIndices.contains(candidate) {
                    return candidate
                }
            }
        }
        return (baseIndex + step + items.count) % items.count
    }

    private func playPrevious(showFullControls: Bool = true) {
        guard canGoPrevious else { return }
        zapDirection = -1
        let target: Int
        if isLiveStream && items.count > 1 {
            target = nextCandidateIndex(from: currentIndex, direction: -1)
        } else {
            target = currentIndex - 1
        }
        load(index: target, showFullControls: showFullControls, allowInstantSwap: true)
    }

    private func playNext(showFullControls: Bool = true) {
        guard canGoNext else { return }
        zapDirection = 1
        let target: Int
        if isLiveStream && items.count > 1 {
            target = nextCandidateIndex(from: currentIndex, direction: 1)
        } else {
            target = currentIndex + 1
        }
        load(index: target, showFullControls: showFullControls, allowInstantSwap: true)
    }

    private func load(index: Int, showFullControls: Bool, allowInstantSwap: Bool = true) {
        preloadTask?.cancel()
        preloadTask = nil
        standbySkipAttempts = 0

        let canSwapNow = allowInstantSwap
            && isLiveStream
            && preloadNextChannel
            && preloadedIndex == index
            && standbyPlayer.playbackError == nil
            && (standbyPlayer.hasRenderedVideo || standbyPlayer.isConnecting)

        saveWatchHistory()

        if canSwapNow {
            // Instant A/B deck swap! Close outgoing TCP socket immediately and unmute preloaded deck.
            let outgoing = player
            let incoming = standbyPlayer
            outgoing.setMuted(true)
            outgoing.stop()
            incoming.setMuted(false)
            activeSlot = (activeSlot == 0) ? 1 : 0
            preloadedIndex = nil
            currentIndex = index
            hasAppliedTrackPreferences = false
            if onClosePlayer != nil {
                TVPlaybackCoordinator.shared.updateNowPlaying(item: currentItem)
            }
            applyTrackPreferencesIfNeeded()
            prefetchEPGAroundCurrent()
            if player.hasRenderedVideo {
                consecutiveAutoSkips = 0
                brokenIndices.remove(currentIndex)
                scheduleNextChannelPreload()
            }
        } else {
            stopStandbyPreload()
            currentIndex = index
            hasAppliedTrackPreferences = false
            if onClosePlayer != nil {
                TVPlaybackCoordinator.shared.updateNowPlaying(item: currentItem)
            }
            player.load(
                currentItem.url,
                startAt: resumeStartSeconds(for: currentItem),
                isLive: isLiveStream,
                muted: false
            )
            prefetchEPGAroundCurrent()
        }

        if showFullControls {
            presentControls()
        } else {
            showZapperBanner()
            restoreFullscreenFocus()
        }
    }

    private func stopStandbyPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preloadedIndex = nil
        standbyPlayer.stop()
    }

    private func scheduleNextChannelPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        guard isInteractive,
              isLiveStream,
              preloadNextChannel,
              !preloadPausedByAuthLimit,
              items.count > 1,
              player.hasRenderedVideo,
              player.playbackError == nil else {
            return
        }

        let targetIdx = nextCandidateIndex(from: currentIndex, direction: zapDirection)
        guard targetIdx != currentIndex else { return }
        if preloadedIndex == targetIdx && (standbyPlayer.hasRenderedVideo || standbyPlayer.isConnecting) {
            return
        }

        let targetURL = items[targetIdx].url
        preloadTask = Task { @MainActor in
            // Short settle delay so the outgoing stream's TCP connection closes cleanly first.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled,
                  isInteractive,
                  isLiveStream,
                  preloadNextChannel,
                  !preloadPausedByAuthLimit else { return }
            preloadedIndex = targetIdx
            standbyPlayer.load(targetURL, startAt: 0, isLive: true, muted: true)
        }
    }

    private func handleActivePlaybackError(_ err: MPVPlaybackError) {
        guard isInteractive, isLiveStream else { return }
        let isSkippableSourceError = (err.origin == .streamSource) && (err.titleKey != "tv.playback.err.auth.title")
        guard isSkippableSourceError else { return }

        brokenIndices.insert(currentIndex)

        let maxSkips = min(max(items.count - 1, 0), 5)
        guard autoSkipBrokenChannels, items.count > 1, consecutiveAutoSkips < maxSkips else { return }

        consecutiveAutoSkips += 1
        TVToastCenter.shared.show(
            icon: "forward.fill",
            message: L("tv.playback.auto_skip_toast", currentItem.title)
        )
        if zapDirection >= 0 {
            playNext(showFullControls: false)
        } else {
            playPrevious(showFullControls: false)
        }
    }

    private func handleStandbyPlaybackError(_ err: MPVPlaybackError) {
        guard let failedIdx = preloadedIndex else { return }
        // If provider rejected the 2nd simultaneous connection (401/403), pause preloading cleanly.
        if err.titleKey == "tv.playback.err.auth.title" {
            preloadPausedByAuthLimit = true
            stopStandbyPreload()
            TVToastCenter.shared.show(
                icon: "exclamationmark.shield.fill",
                message: L("tv.playback.preload_limit_paused")
            )
            return
        }

        // Source error on standby channel (404 / empty / timeout): mark broken & preload the next working channel!
        if err.origin == .streamSource {
            brokenIndices.insert(failedIdx)
            preloadedIndex = nil
            standbyPlayer.stop()
            if autoSkipBrokenChannels && standbySkipAttempts < 4 {
                standbySkipAttempts += 1
                scheduleNextChannelPreload()
            }
        }
    }

    private func prefetchEPGAroundCurrent() {
        guard isLiveStream, !items.isEmpty else { return }
        let count = items.count
        var ids: [Int] = []
        for offset in -2...2 {
            let idx = (currentIndex + offset + count) % count
            if let raw = items[idx].historyTags?.streamId, let sid = Int(raw), !ids.contains(sid) {
                ids.append(sid)
            }
        }
        epgService.prefetch(streamIds: ids)
    }

    private func resumeStartSeconds(for item: PlayableItem) -> TimeInterval {
        guard let resumeMs = item.resumeTimeMs, resumeMs > 5000 else { return 0 }
        guard item.historyTags?.type != "live" else { return 0 }
        return Double(resumeMs) / 1000.0
    }

    // MARK: - Watch history

    private func startSaveHistoryTimer() {
        saveHistoryTimer?.invalidate()
        saveHistoryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in saveWatchHistoryIfPlaying() }
        }
    }

    @MainActor
    private func saveWatchHistoryIfPlaying() {
        guard !player.isPaused else { return }
        saveWatchHistory()
    }

    private func saveWatchHistory() {
        guard let tags = currentItem.historyTags else { return }
        let currentMs = Int(player.position * 1000)
        let durationMs = Int(player.duration * 1000)
        let isLive = tags.type == "live"
        if !isLive && durationMs <= 0 { return }

        let exclusions = ContinueWatchingExcludedCategoryStore.shared.exclusionSet(
            playlistId: tags.playlistId
        )

        let history = DBWatchHistory(
            id: "\(tags.playlistId)_\(tags.type)_\(tags.streamId)",
            playlistId: tags.playlistId,
            streamId: tags.streamId,
            type: tags.type,
            lastTimeMs: isLive ? 0 : currentMs,
            durationMs: isLive ? 0 : durationMs,
            lastWatchedAt: Date(),
            seriesId: tags.seriesId,
            title: tags.title,
            secondaryTitle: tags.secondaryTitle,
            imageURL: tags.imageURL,
            containerExtension: tags.containerExtension
        )

        Task {
            do {
                try await AppDatabase.shared.write { db in
                    if !exclusions.isEmpty,
                       try ContinueWatchingExclusionResolver.isExcluded(
                        playlistId: tags.playlistId,
                        type: tags.type,
                        streamId: tags.streamId,
                        seriesId: tags.seriesId,
                        exclusions: exclusions,
                        db: db
                       ) {
                        return
                    }
                    try history.save(db)
                }
            } catch {
                print("[WatchHistory] save failed: \(error)")
            }
        }
    }

    // MARK: - Seek

    private func stepSeek(_ direction: TimeInterval) {
        let duration = max(player.duration, 0)
        let target: TimeInterval
        if duration > 0 {
            target = min(max(player.position + direction, 0), duration)
        } else {
            target = max(player.position + direction, 0)
        }
        player.seek(to: target)
        presentControls()
    }

    // MARK: - Quality badge

    private var streamQualityLabel: String? {
        guard player.videoHeight > 0 else { return nil }
        let res: String
        if player.videoHeight >= 2000 || player.videoWidth >= 3800 {
            res = "4K"
        } else if player.videoHeight >= 1000 {
            res = "1080p"
        } else if player.videoHeight >= 700 {
            res = "720p"
        } else {
            res = "\(player.videoHeight)p"
        }
        var parts = [res]
        if player.streamFPS >= 23 {
            let roundedFPS = Int(player.streamFPS.rounded())
            parts.append("\(roundedFPS) fps")
        }
        if player.isHDR {
            parts.append("HDR")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Overlays

    private var liveZapperBanner: some View {
        VStack {
            Spacer()
            HStack(alignment: .center, spacing: 24) {
                ChannelLogoBadge(
                    url: currentItem.historyTags?.imageURL.flatMap(URL.init(string:)),
                    width: 68,
                    height: 48,
                    cornerRadius: 12
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("CANLI")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.red, in: Capsule())

                        if hasMultipleItems {
                            Text("\(currentIndex + 1) / \(items.count)")
                                .font(.callout.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.75))
                        }

                        if let quality = streamQualityLabel {
                            Text(quality)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.18), in: Capsule())
                        }

                        if let current = currentEPG?.current {
                            Text(current.timeRangeText)
                                .font(.callout.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.72))
                        }

                        if isPreloadReady {
                            HStack(spacing: 5) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 12, weight: .bold))
                                Text(L("tv.playback.preload_ready"))
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.green)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.green.opacity(0.16), in: Capsule())
                        }
                    }

                    Text(currentItem.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let current = currentEPG?.current {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 12) {
                                Text(current.title)
                                    .font(.headline.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)

                                if let next = currentEPG?.next {
                                    Text("·")
                                        .foregroundStyle(.white.opacity(0.4))
                                    Text("\(L("tv.epg.next_prefix")): \(next.title)")
                                        .font(.callout)
                                        .foregroundStyle(.white.opacity(0.62))
                                        .lineLimit(1)
                                }
                            }

                            EPGProgressBar(progress: current.progress(), height: 4)
                                .frame(maxWidth: 460)
                        }
                    }

                    Text(L("tv.player.remote_hint"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 2)
                }
                Spacer()
            }
            .padding(.horizontal, 38)
            .padding(.vertical, 24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .padding(.horizontal, 80)
            .padding(.bottom, 54)
        }
    }

    private var connectingBadge: some View {
        HStack(spacing: 14) {
            ProgressView()
                .tint(.white)
            Text(L("tv.playback.connecting"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.62), in: Capsule())
        .overlay(
            Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private func errorOverlay(_ error: MPVPlaybackError) -> some View {
        let isSource = error.origin == .streamSource
        let badgeColor: Color = isSource ? .orange : .red
        let iconName = isSource ? "antenna.radiowaves.left.and.right.slash" : "exclamationmark.triangle.fill"
        let retryFocused = focusedControl == .errorRetry
        let nextFocused = focusedControl == .errorNext

        return VStack(spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 18, weight: .bold))
                Text(L(isSource ? "tv.playback.badge.source" : "tv.playback.badge.player"))
                    .font(.system(size: 15, weight: .bold))
                    .tracking(0.8)
            }
            .foregroundStyle(badgeColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(badgeColor.opacity(0.18), in: Capsule())
            .overlay(Capsule().strokeBorder(badgeColor.opacity(0.45), lineWidth: 1))

            Text(L(error.titleKey))
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(L(error.detailKey))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 740)

            if !error.technicalDetail.isEmpty {
                Text(error.technicalDetail)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(maxWidth: 780)
            }

            HStack(spacing: 18) {
                Button {
                    brokenIndices.remove(currentIndex)
                    consecutiveAutoSkips = 0
                    load(index: currentIndex, showFullControls: false, allowInstantSwap: false)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 18, weight: .semibold))
                        Text(L("tv.playback.retry"))
                            .font(.system(size: 20, weight: .semibold))
                    }
                    .foregroundStyle(retryFocused ? .black : .white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 13)
                    .background(
                        Capsule().fill(retryFocused ? Color.white : Color.white.opacity(0.16))
                    )
                }
                .buttonStyle(AppleTVFlatButtonStyle())
                .scaleEffect(retryFocused ? 1.05 : 1.0)
                .animation(.easeOut(duration: 0.13), value: retryFocused)
                .focused($focusedControl, equals: .errorRetry)

                if canGoNext {
                    Button {
                        playNext(showFullControls: false)
                    } label: {
                        HStack(spacing: 10) {
                            Text(L("tv.playback.next_channel"))
                                .font(.system(size: 20, weight: .semibold))
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 18, weight: .semibold))
                        }
                        .foregroundStyle(nextFocused ? .black : .white)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 13)
                        .background(
                            Capsule().fill(nextFocused ? Color.white : Color.accentColor.opacity(0.75))
                        )
                    }
                    .buttonStyle(AppleTVFlatButtonStyle())
                    .scaleEffect(nextFocused ? 1.05 : 1.0)
                    .animation(.easeOut(duration: 0.13), value: nextFocused)
                    .focused($focusedControl, equals: .errorNext)
                }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 48)
        .padding(.vertical, 36)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(badgeColor.opacity(0.32), lineWidth: 1.5)
        )
        .onMoveCommand { direction in
            if isLiveStream {
                switch direction {
                case .up:
                    if canGoNext { playNext(showFullControls: false) }
                case .down:
                    if canGoPrevious { playPrevious(showFullControls: false) }
                default:
                    break
                }
            }
        }
        .onAppear {
            DispatchQueue.main.async {
                focusedControl = canGoNext ? .errorNext : .errorRetry
            }
        }
    }

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                if !isLiveStream {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(currentItem.title.isEmpty ? player.mediaTitle : currentItem.title)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                        HStack(spacing: 12) {
                            if hasMultipleItems {
                                Text("\(currentIndex + 1) / \(items.count)")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                            if let quality = streamQualityLabel {
                                Text(quality)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.white.opacity(0.18), in: Capsule())
                            }
                        }
                        if player.isPaused {
                            Label("Duraklatıldı", systemImage: "pause.fill")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.8))
                        }
                    }
                } else if player.isPaused {
                    Label("Duraklatıldı", systemImage: "pause.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.5), in: Capsule())
                }
                Spacer()
                if showDebug {
                    debugPanel
                }
                HStack(spacing: 16) {
                    if isLiveStream && currentLiveStreamId != nil {
                        circleIconButton(
                            systemName: isCurrentFavorite ? "heart.fill" : "heart",
                            isEnabled: true,
                            accentTint: isCurrentFavorite ? .pink : nil,
                            focusTag: .favorite,
                            action: {
                                toggleFavorite(for: currentItem)
                                scheduleAutoHide()
                            }
                        )
                    }
                    if hasLiveCategories {
                        circleIconButton(
                            systemName: "folder",
                            isEnabled: true,
                            focusTag: .categoryList,
                            action: {
                                hideTask?.cancel()
                                controlsVisible = false
                                showCategoryList = true
                            }
                        )
                    }
                    if isLiveStream && hasMultipleItems {
                        circleIconButton(
                            systemName: "list.bullet",
                            isEnabled: true,
                            focusTag: .channelList,
                            action: {
                                hideTask?.cancel()
                                controlsVisible = false
                                drawerItems = nil
                                drawerCategoryId = nil
                                showChannelList = true
                            }
                        )
                    }
                    if !isLiveStream && hasMultipleItems {
                        circleIconButton(
                            systemName: "backward.end.fill",
                            isEnabled: canGoPrevious,
                            focusTag: .previous,
                            action: { playPrevious(showFullControls: true) }
                        )
                        circleIconButton(
                            systemName: "forward.end.fill",
                            isEnabled: canGoNext,
                            focusTag: .next,
                            action: { playNext(showFullControls: true) }
                        )
                    }
                    if let sid = currentLiveStreamId, canMatchEPG {
                        circleIconButton(
                            systemName: "calendar.badge.clock",
                            isEnabled: true,
                            focusTag: .epgMatch,
                            action: {
                                hideTask?.cancel()
                                epgMappingTarget = EPGChannelMappingTarget(
                                    streamId: sid,
                                    channelName: currentItem.title,
                                    logoURL: currentItem.historyTags?.imageURL.flatMap(URL.init(string:))
                                )
                            }
                        )
                    }
                    circleIconButton(
                        systemName: "info.circle",
                        isEnabled: true,
                        focusTag: .stats,
                        action: {
                            showDebug.toggle()
                            scheduleAutoHide()
                        }
                    )
                    circleIconButton(
                        systemName: "gearshape.fill",
                        isEnabled: true,
                        focusTag: .settings,
                        action: {
                            showSettings = true
                            hideTask?.cancel()
                        }
                    )
                }
                .focusSection()
            }
            .padding(.horizontal, 60)
            .padding(.top, 40)

            Spacer()

            if isLiveStream {
                liveBottomBar
            } else {
                scrubberControl
                    .padding(.horizontal, 80)
                    .padding(.bottom, 60)
            }
        }
        .background(
            LinearGradient(
                colors: [.black.opacity(0.62), .clear, .clear, .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    private var liveBottomBar: some View {
        liveZapperBanner
            .contentShape(Rectangle())
            .focusable(true)
            .focused($focusedControl, equals: .scrubber)
            .onMoveCommand { direction in
                switch direction {
                case .left:
                    if hasLiveCategories {
                        hideTask?.cancel()
                        controlsVisible = false
                        showCategoryList = true
                    }
                case .right:
                    if hasMultipleItems {
                        hideTask?.cancel()
                        controlsVisible = false
                        drawerItems = nil
                        drawerCategoryId = nil
                        showChannelList = true
                    }
                case .down:
                    if canGoPrevious { playPrevious(showFullControls: false) }
                default:
                    break
                }
            }
            .onTapGesture {
                hideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
                restoreFullscreenFocus()
            }
    }

    private func circleIconButton(
        systemName: String,
        isEnabled: Bool,
        accentTint: Color? = nil,
        focusTag: PlayerControl,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedControl == focusTag
        let iconColor: Color = {
            if isFocused { return accentTint ?? .black }
            return accentTint ?? .white
        }()
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 58, height: 58)
                .background(
                    Circle()
                        .fill(isFocused ? Color.white : Color.black.opacity(0.45))
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isFocused ? Color.white : Color.white.opacity(0.18),
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(AppleTVFlatButtonStyle())
        .scaleEffect(isFocused ? 1.1 : 1.0)
        .shadow(color: isFocused ? .black.opacity(0.4) : .clear, radius: 10, y: 4)
        .animation(.easeOut(duration: 0.13), value: isFocused)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.35)
        .focused($focusedControl, equals: focusTag)
    }

    // MARK: - Scrubber control

    private var scrubberControl: some View {
        let duration = max(player.duration, 0.1)
        let displayPosition = min(max(player.position, 0), duration)
        let progress = displayPosition / duration
        let isFocused = focusedControl == .scrubber

        return VStack(spacing: 12) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.25))
                        .frame(height: isFocused ? 10 : 6)
                    Capsule()
                        .fill(isFocused ? Color.yellow : .white)
                        .frame(width: max(0, geo.size.width * progress),
                               height: isFocused ? 10 : 6)
                    Circle()
                        .fill(isFocused ? Color.yellow : .white)
                        .frame(width: isFocused ? 24 : 14, height: isFocused ? 24 : 14)
                        .offset(x: max(0, min(geo.size.width, geo.size.width * progress)) - (isFocused ? 12 : 7))
                        .shadow(color: .black.opacity(0.4), radius: 6)
                }
                .frame(height: 24)
                .animation(.easeInOut(duration: 0.15), value: isFocused)
            }
            .frame(height: 24)

            HStack {
                Text(format(displayPosition))
                    .monospacedDigit()
                Spacer()
                Text(format(duration))
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))
        }
        .contentShape(Rectangle())
        .focusable(true)
        .focused($focusedControl, equals: .scrubber)
        .onMoveCommand { direction in
            switch direction {
            case .left:  stepSeek(-seekStepSeconds)
            case .right: stepSeek(+seekStepSeconds)
            default: break
            }
        }
        .onTapGesture {
            player.togglePause()
            presentControls()
        }
    }

    // MARK: - Controls visibility

    private func presentControls() {
        zapperHideTask?.cancel()
        zapperBannerVisible = false
        withAnimation(.easeInOut(duration: 0.2)) {
            controlsVisible = true
        }
        DispatchQueue.main.async {
            if focusedControl == nil || focusedControl == .surface {
                if isLiveStream {
                    if currentLiveStreamId != nil {
                        focusedControl = .favorite
                    } else {
                        focusedControl = hasMultipleItems ? .channelList : .settings
                    }
                } else {
                    focusedControl = .scrubber
                }
            }
        }
        scheduleAutoHide()
    }

    private func showZapperBanner() {
        zapperHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            zapperBannerVisible = true
        }
        let delay = zapperHideSeconds
        zapperHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                zapperBannerVisible = false
            }
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        let delay = autoHideSeconds
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard !player.isPaused, !showSettings, !showChannelList, !showCategoryList, epgMappingTarget == nil else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                controlsVisible = false
            }
            restoreFullscreenFocus()
        }
    }

    // MARK: - Debug

    private var debugPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            debugRow("Delivered", String(format: "%.1f fps", player.deliveredFPS))
            debugRow("Stream",    String(format: "%.2f fps", player.streamFPS))
            debugRow("Dropped",   "\(player.droppedFrameCount)")
            debugRow("Delayed",   "\(player.delayedFrameCount)")
            debugRow("Codec",     player.videoCodec.isEmpty ? "—" : player.videoCodec)
            debugRow("HW decode", player.hwdecCurrent.isEmpty ? "sw" : player.hwdecCurrent)
            debugRow("Resolution", player.videoWidth > 0 ? "\(player.videoWidth)×\(player.videoHeight)" : "—")
            debugRow("HDR", player.isHDR ? "Yes (tone-mapped)" : "SDR")
        }
        .font(.system(size: 22, weight: .medium, design: .monospaced))
        .foregroundStyle(.white)
        .padding(16)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }

    private func debugRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(.white.opacity(0.7)).frame(width: 140, alignment: .leading)
            Text(value).foregroundStyle(.white)
        }
    }

    private func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - In-Player Live Category Drawer (Left Arrow; Left again -> Main Menu)

private struct LiveCategoryDrawer: View {
    let activeCategoryId: String?
    let onSelectCategory: (String) -> Void
    let onOpenMainMenu: (() -> Void)?
    let onClose: () -> Void

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @FocusState private var focusedCategoryId: String?

    private var categories: [LiveTVTabView.SidebarCategory] {
        let favCount = contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }.count
        return LiveTVTabView.buildCategories(
            liveCategories: contentStore.liveCategories,
            liveStreams: contentStore.liveStreams,
            streamsByCategoryId: contentStore.liveStreamsByCategoryId,
            favoriteCount: favCount
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Text(L("tv.live.categories"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    if onOpenMainMenu != nil {
                        Text(L("tv.player.double_left_menu"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    Text("\(categories.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 24)
                .padding(.top, 36)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 5) {
                            ForEach(categories) { cat in
                                let isCurrent = cat.id == activeCategoryId
                                let isFocused = focusedCategoryId == cat.id
                                Button {
                                    onSelectCategory(cat.id)
                                } label: {
                                    HStack(spacing: 10) {
                                        Capsule()
                                            .fill(isCurrent && !isFocused ? Color.accentColor : Color.clear)
                                            .frame(width: 3, height: 18)

                                        if let icon = cat.icon {
                                            Image(systemName: icon)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(
                                                    isFocused
                                                        ? .black
                                                        : (cat.id == LiveTVTabView.favoritesCategoryId ? .pink : .white.opacity(0.8))
                                                )
                                        }

                                        Text(cat.title)
                                            .font(.system(size: 20, weight: isCurrent || isFocused ? .semibold : .regular))
                                            .foregroundStyle(isFocused ? .black : .white)
                                            .lineLimit(1)

                                        Spacer(minLength: 8)

                                        Text("\(cat.count)")
                                            .font(.system(size: 15, weight: .medium).monospacedDigit())
                                            .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.45))

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.3))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(
                                                isFocused
                                                    ? Color.white
                                                    : (isCurrent ? Color.white.opacity(0.14) : Color.white.opacity(0.04))
                                            )
                                    )
                                }
                                .buttonStyle(AppleTVFlatButtonStyle())
                                .scaleEffect(isFocused ? 1.015 : 1.0)
                                .animation(.easeOut(duration: 0.13), value: isFocused)
                                .id(cat.id)
                                .focused($focusedCategoryId, equals: cat.id)
                                .onMoveCommand { dir in
                                    if dir == .right {
                                        onSelectCategory(cat.id)
                                    } else if dir == .left, let onOpenMainMenu {
                                        onOpenMainMenu()
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 40)
                    }
                    .onAppear {
                        let initial = activeCategoryId ?? categories.first?.id
                        DispatchQueue.main.async {
                            focusedCategoryId = initial
                            if let initial {
                                proxy.scrollTo(initial, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(width: 440)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.76))
            .ignoresSafeArea()

            Spacer()
        }
        .onExitCommand { onClose() }
    }
}

// MARK: - In-Player Live Channel Drawer (Right Arrow)

private struct LiveChannelDrawer: View {
    let title: String
    let items: [PlayableItem]
    let currentIndex: Int
    let isCurrentPlayingQueue: Bool
    let onSelect: (Int) -> Void
    let onToggleFavorite: (PlayableItem) -> Void
    let onMatchEPG: ((PlayableItem) -> Void)?
    let onOpenCategories: (() -> Void)?
    let onClose: () -> Void

    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @FocusState private var focusedIndex: Int?

    var body: some View {
        HStack(spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text("\(items.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 24)
                .padding(.top, 36)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                                let isCurrent = isCurrentPlayingQueue && idx == currentIndex
                                let isFocused = focusedIndex == idx
                                let sid = item.historyTags.flatMap { Int($0.streamId) }
                                let epg = sid.flatMap { epgService.snapshot(for: $0) }
                                let isFav = sid.map { favoritesStore.isFavorite(streamId: $0, type: "live") } ?? false

                                Button {
                                    onSelect(idx)
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("\(idx + 1)")
                                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(
                                                isFocused ? .black.opacity(0.6) : (isCurrent ? Color.accentColor : .white.opacity(0.45))
                                            )
                                            .frame(width: 38, alignment: .trailing)

                                        ChannelLogoBadge(
                                            url: item.historyTags?.imageURL.flatMap(URL.init(string:)),
                                            width: 44,
                                            height: 30,
                                            cornerRadius: 7
                                        )

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 7) {
                                                Text(item.title)
                                                    .font(.system(size: 20, weight: .semibold))
                                                    .foregroundStyle(isFocused ? .black : .white)
                                                    .lineLimit(1)

                                                if isFav {
                                                    Image(systemName: "heart.fill")
                                                        .font(.system(size: 13, weight: .bold))
                                                        .foregroundStyle(isFocused ? .red : .pink)
                                                }
                                            }

                                            if let current = epg?.current {
                                                Text(current.title)
                                                    .font(.system(size: 15))
                                                    .foregroundStyle(isFocused ? .black.opacity(0.72) : .white.opacity(0.62))
                                                    .lineLimit(1)

                                                EPGProgressBar(
                                                    progress: current.progress(),
                                                    height: 3,
                                                    trackColor: isFocused ? .black.opacity(0.18) : .white.opacity(0.18)
                                                )
                                                .frame(maxWidth: 260)
                                            }
                                        }

                                        Spacer(minLength: 8)

                                        if isCurrent {
                                            Image(systemName: "waveform")
                                                .font(.callout.weight(.bold))
                                                .foregroundStyle(isFocused ? .black : Color.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(
                                                isFocused
                                                    ? Color.white
                                                    : (isCurrent ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.05))
                                            )
                                    )
                                }
                                .buttonStyle(AppleTVFlatButtonStyle())
                                .scaleEffect(isFocused ? 1.012 : 1.0)
                                .animation(.easeOut(duration: 0.13), value: isFocused)
                                .id(idx)
                                .focused($focusedIndex, equals: idx)
                                .onMoveCommand { dir in
                                    if dir == .left, let onOpenCategories {
                                        onOpenCategories()
                                    } else if dir == .down && idx == items.count - 1 && items.count > 1 {
                                        focusedIndex = 0
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            proxy.scrollTo(0, anchor: .top)
                                        }
                                    } else if dir == .up && idx == 0 && items.count > 1 {
                                        let last = items.count - 1
                                        focusedIndex = last
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            proxy.scrollTo(last, anchor: .bottom)
                                        }
                                    }
                                }
                                .onPlayPauseCommand {
                                    onToggleFavorite(item)
                                }
                                .contextMenu {
                                    Button {
                                        onToggleFavorite(item)
                                    } label: {
                                        Label(
                                            isFav ? L("favorites.remove") : L("favorites.add"),
                                            systemImage: isFav ? "heart.slash" : "heart"
                                        )
                                    }
                                    if let onMatchEPG {
                                        Button {
                                            onMatchEPG(item)
                                        } label: {
                                            Label(L("tv.epg.match_channel"), systemImage: "calendar.badge.clock")
                                        }
                                    }
                                }
                                .onAppear {
                                    if let sid { epgService.requestIfNeeded(streamId: sid) }
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 40)
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            focusedIndex = currentIndex
                            proxy.scrollTo(currentIndex, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 640)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.76))
            .ignoresSafeArea()
        }
        .onExitCommand { onClose() }
    }
}

// MARK: - Settings panel

private struct SettingsPanel: View {
    @ObservedObject var player: MPVPlayer
    @Binding var showDebug: Bool
    var onClose: () -> Void

    private enum FocusTarget: Hashable { case close, debug, video, audio, subtitle }
    @FocusState private var focused: FocusTarget?

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .center) {
                    Text("Ayarlar")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        showDebug.toggle()
                    } label: {
                        Label(
                            showDebug ? "4K / FPS İstatistikleri: Açık" : "4K / FPS İstatistikleri: Kapalı",
                            systemImage: "speedometer"
                        )
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                    }
                    .focused($focused, equals: .debug)

                    Button(action: onClose) {
                        Label("Kapat", systemImage: "xmark")
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                    }
                    .focused($focused, equals: .close)
                }

                trackSection(
                    title: "Video",
                    tracks: player.videoTracks,
                    selectedID: player.selectedVideoTrackID,
                    kind: .video,
                    allowDisable: false,
                    focusTag: .video
                )

                trackSection(
                    title: "Ses",
                    tracks: player.audioTracks,
                    selectedID: player.selectedAudioTrackID,
                    kind: .audio,
                    allowDisable: true,
                    focusTag: .audio
                )

                trackSection(
                    title: "Altyazı",
                    tracks: player.subtitleTracks,
                    selectedID: player.selectedSubtitleTrackID,
                    kind: .sub,
                    allowDisable: true,
                    focusTag: .subtitle
                )

                Spacer()
            }
            .padding(.horizontal, 120)
            .padding(.vertical, 80)
        }
        .onAppear {
            DispatchQueue.main.async {
                focused = !player.audioTracks.isEmpty ? .audio : .close
            }
        }
        .onExitCommand { onClose() }
    }

    @ViewBuilder
    private func trackSection(
        title: String,
        tracks: [MPVTrack],
        selectedID: Int64,
        kind: MPVTrack.Kind,
        allowDisable: Bool,
        focusTag: FocusTarget
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))

            if tracks.isEmpty && !allowDisable {
                Text("Kullanılabilir parça yok")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.5))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        if allowDisable {
                            trackButton(
                                label: "Kapalı",
                                isSelected: selectedID <= 0,
                                action: { selectTrack(kind: kind, track: nil) }
                            )
                        }
                        ForEach(tracks) { track in
                            trackButton(
                                label: track.displayName,
                                isSelected: selectedID == track.id,
                                action: { selectTrack(kind: kind, track: track) }
                            )
                        }
                    }
                    .padding(.vertical, 8)
                }
                .focused($focused, equals: focusTag)
            }
        }
    }

    private func selectTrack(kind: MPVTrack.Kind, track: MPVTrack?) {
        player.selectTrack(kind: kind, id: track?.id ?? 0)
        switch kind {
        case .audio:
            if let track { TrackPreferenceStore.saveAudio(from: track) }
        case .sub:
            if let track { TrackPreferenceStore.saveSubtitle(from: track) }
            else { TrackPreferenceStore.saveSubtitleDisabled() }
        case .video:
            if let track { TrackPreferenceStore.saveVideo(from: track) }
        }
    }

    private func trackButton(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                }
                Text(label)
                    .lineLimit(1)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .buttonStyle(.card)
    }
}

// MARK: - Video surface

struct MPVVideoSurfaceView: UIViewRepresentable {
    let player: MPVPlayer
    let streamFPS: Double
    let videoWidth: Int
    let videoHeight: Int
    var isActiveDisplay: Bool = true

    func makeUIView(context: Context) -> MPVVideoView {
        MPVVideoView(player: player, isActiveDisplay: isActiveDisplay)
    }

    func updateUIView(_ uiView: MPVVideoView, context: Context) {
        uiView.isActiveDisplay = isActiveDisplay
        if isActiveDisplay {
            uiView.updateDisplayCriteria(
                refreshRate: streamFPS,
                width: videoWidth,
                height: videoHeight
            )
        }
    }

    /// Runs synchronously when SwiftUI removes the view from the hierarchy.
    /// Must invalidate the display link *before* the MPVPlayer disposes its
    /// render context, otherwise a pending tick reads a freed pointer and crashes.
    static func dismantleUIView(_ uiView: MPVVideoView, coordinator: ()) {
        uiView.teardown()
    }
}
