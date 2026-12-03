import AVFoundation
import SwiftUI
import UIKit
import GRDB

private enum PlayerControl: Hashable {
    case surface
    case channelList
    case previous
    case next
    case stats
    case settings
    case scrubber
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
    let items: [PlayableItem]

    @StateObject private var player = MPVPlayer()
    @ObservedObject private var epgService = TVEPGService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var currentIndex: Int
    @State private var controlsVisible = false
    @State private var zapperBannerVisible = false
    @State private var hideTask: Task<Void, Never>?
    @State private var zapperHideTask: Task<Void, Never>?
    @State private var showDebug = false
    @State private var showSettings = false
    @State private var showChannelList = false
    @State private var hasAppliedTrackPreferences = false

    @State private var saveHistoryTimer: Timer?

    @FocusState private var focusedControl: PlayerControl?

    init(items: [PlayableItem], startIndex: Int = 0) {
        precondition(!items.isEmpty, "PlayerView requires at least one item")
        self.items = items
        self._currentIndex = State(initialValue: max(0, min(startIndex, items.count - 1)))
    }

    init(url: URL, title: String?) {
        self.items = [PlayableItem(url: url, title: title ?? "")]
        self._currentIndex = State(initialValue: 0)
    }

    init(url: URL, title: String?, historyTags: WatchHistoryTags?, resumeTimeMs: Int? = nil) {
        self.items = [PlayableItem(url: url, title: title ?? "",
                                   historyTags: historyTags, resumeTimeMs: resumeTimeMs)]
        self._currentIndex = State(initialValue: 0)
    }

    private var currentItem: PlayableItem { items[currentIndex] }
    private var isLiveStream: Bool { currentItem.historyTags?.type == "live" }
    private var currentLiveStreamId: Int? {
        guard isLiveStream, let raw = currentItem.historyTags?.streamId else { return nil }
        return Int(raw)
    }
    private var currentEPG: TVEPGSnapshot? {
        guard let sid = currentLiveStreamId else { return nil }
        return epgService.snapshot(for: sid)
    }
    private var canGoPrevious: Bool { currentIndex > 0 }
    private var canGoNext: Bool { currentIndex < items.count - 1 }
    private var hasMultipleItems: Bool { items.count > 1 }

    private let autoHideSeconds: UInt64 = 5
    private let zapperHideSeconds: UInt64 = 3
    private let seekStepSeconds: TimeInterval = 10

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MPVVideoSurfaceView(
                player: player,
                streamFPS: player.streamFPS,
                videoWidth: player.videoWidth,
                videoHeight: player.videoHeight
            )
            .ignoresSafeArea()

            // Fullscreen Siri Remote focus receiver (clickpad + touch surface swipes).
            // Active whenever controls, channel drawer, and settings are hidden so
            // Up/Down live channel zapping works instantly with zero focus interference.
            if !controlsVisible && !showChannelList && !showSettings {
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

            if let error = player.errorMessage {
                errorOverlay(error)
            }

            // Lightweight live channel zapper HUD (doesn't steal focus while zapping)
            if isLiveStream && zapperBannerVisible && !controlsVisible && !showChannelList {
                liveZapperBanner
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            if controlsVisible && !showChannelList {
                controlsOverlay
                    .transition(.opacity)
            }

            if showChannelList {
                LiveChannelDrawer(
                    items: items,
                    currentIndex: currentIndex,
                    onSelect: { idx in
                        showChannelList = false
                        if idx != currentIndex {
                            load(index: idx, showFullControls: false)
                        } else {
                            restoreFullscreenFocus()
                        }
                    },
                    onClose: {
                        showChannelList = false
                        restoreFullscreenFocus()
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: controlsVisible)
        .animation(.easeInOut(duration: 0.22), value: zapperBannerVisible)
        .animation(.easeInOut(duration: 0.22), value: showChannelList)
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
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.load(currentItem.url, startAt: resumeStartSeconds(for: currentItem))
            prefetchEPGAroundCurrent()
            startSaveHistoryTimer()
            if isLiveStream {
                controlsVisible = false
                showZapperBanner()
                restoreFullscreenFocus()
            } else {
                presentControls()
            }
        }
        .onDisappear {
            hideTask?.cancel()
            zapperHideTask?.cancel()
            saveHistoryTimer?.invalidate()
            saveHistoryTimer = nil
            saveWatchHistory()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onPlayPauseCommand {
            player.togglePause()
            presentControls()
        }
        .onExitCommand {
            if showChannelList {
                showChannelList = false
                restoreFullscreenFocus()
            } else if controlsVisible {
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
                hideTask?.cancel()
                restoreFullscreenFocus()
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
    }

    // MARK: - Siri Remote (Touchpad + Clickpad) Fullscreen Handling

    private func handleFullscreenMove(_ direction: MoveCommandDirection) {
        if isLiveStream {
            switch direction {
            case .up:
                // Channel + (Sonraki kanal)
                if canGoNext {
                    playNext(showFullControls: false)
                } else {
                    showZapperBanner()
                }
            case .down:
                // Channel - (Önceki kanal)
                if canGoPrevious {
                    playPrevious(showFullControls: false)
                } else {
                    showZapperBanner()
                }
            case .left, .right:
                // Open channel list drawer if we have a channel queue; otherwise show controls.
                if hasMultipleItems {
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
            presentControls()
        } else {
            player.togglePause()
            presentControls()
        }
    }

    private func restoreFullscreenFocus() {
        DispatchQueue.main.async {
            if !controlsVisible && !showChannelList && !showSettings {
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

    // MARK: - Queue navigation

    private func playPrevious(showFullControls: Bool = true) {
        guard canGoPrevious else { return }
        load(index: currentIndex - 1, showFullControls: showFullControls)
    }

    private func playNext(showFullControls: Bool = true) {
        guard canGoNext else { return }
        load(index: currentIndex + 1, showFullControls: showFullControls)
    }

    private func load(index: Int, showFullControls: Bool) {
        saveWatchHistory()
        currentIndex = index
        hasAppliedTrackPreferences = false
        player.load(currentItem.url, startAt: resumeStartSeconds(for: currentItem))
        prefetchEPGAroundCurrent()
        if showFullControls {
            presentControls()
        } else {
            showZapperBanner()
            restoreFullscreenFocus()
        }
    }

    private func prefetchEPGAroundCurrent() {
        guard isLiveStream else { return }
        let lo = max(0, currentIndex - 2)
        let hi = min(items.count - 1, currentIndex + 2)
        guard lo <= hi else { return }
        let ids = (lo...hi).compactMap { idx -> Int? in
            guard let raw = items[idx].historyTags?.streamId else { return nil }
            return Int(raw)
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
                    } else if hasMultipleItems {
                        Text(L("tv.player.remote_hint"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                    }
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

    private func errorOverlay(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.red)
            Text(error)
                .font(.title3)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 80)
        }
    }

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(currentItem.title.isEmpty ? player.mediaTitle : currentItem.title)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                    HStack(spacing: 12) {
                        if isLiveStream {
                            Text("CANLI")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.red, in: Capsule())
                        }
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
                        if isLiveStream, let current = currentEPG?.current {
                            Text(current.timeRangeText)
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    if isLiveStream, let current = currentEPG?.current {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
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
                                .frame(maxWidth: 420)
                        }
                        .padding(.top, 2)
                    }
                    if player.isPaused {
                        Label("Duraklatıldı", systemImage: "pause.fill")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                Spacer()
                if showDebug {
                    debugPanel
                }
                if isLiveStream && hasMultipleItems {
                    circleIconButton(
                        systemName: "list.bullet",
                        isEnabled: true,
                        focusTag: .channelList,
                        action: {
                            hideTask?.cancel()
                            controlsVisible = false
                            showChannelList = true
                        }
                    )
                }
                if hasMultipleItems {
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
            .padding(.horizontal, 60)
            .padding(.top, 40)

            Spacer()

            if isLiveStream {
                liveBottomBar
                    .padding(.horizontal, 80)
                    .padding(.bottom, 54)
            } else {
                scrubberControl
                    .padding(.horizontal, 80)
                    .padding(.bottom, 60)
            }
        }
        .background(
            LinearGradient(
                colors: [.black.opacity(0.65), .clear, .clear, .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    private var liveBottomBar: some View {
        HStack {
            if hasMultipleItems {
                Text(L("tv.player.remote_hint"))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .focusable(true)
        .focused($focusedControl, equals: .scrubber)
        .onMoveCommand { direction in
            switch direction {
            case .left:
                if hasMultipleItems {
                    hideTask?.cancel()
                    controlsVisible = false
                    showChannelList = true
                }
            case .right:
                if hasMultipleItems {
                    hideTask?.cancel()
                    controlsVisible = false
                    showChannelList = true
                }
            case .down:
                if canGoPrevious { playPrevious(showFullControls: false) }
            default:
                break
            }
        }
        .onTapGesture {
            player.togglePause()
            presentControls()
        }
    }

    private func circleIconButton(
        systemName: String,
        isEnabled: Bool,
        focusTag: PlayerControl,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 32, weight: .semibold))
                .padding(20)
        }
        .buttonStyle(.plain)
        .background(.black.opacity(0.35), in: Circle())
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
                focusedControl = isLiveStream && hasMultipleItems ? .channelList : .scrubber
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
            guard !player.isPaused, !showSettings, !showChannelList else { return }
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

// MARK: - In-Player Live Channel Drawer (Siri Remote Touchpad + Clickpad)

private struct LiveChannelDrawer: View {
    let items: [PlayableItem]
    let currentIndex: Int
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    @ObservedObject private var epgService = TVEPGService.shared
    @FocusState private var focusedIndex: Int?

    var body: some View {
        HStack(spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(L("tv.player.channel_list"))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(currentIndex + 1) / \(items.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(.horizontal, 28)
                .padding(.top, 36)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                                let isCurrent = idx == currentIndex
                                let isFocused = focusedIndex == idx
                                let sid = item.historyTags.flatMap { Int($0.streamId) }
                                let epg = sid.flatMap { epgService.snapshot(for: $0) }

                                Button {
                                    onSelect(idx)
                                } label: {
                                    HStack(spacing: 14) {
                                        Text("\(idx + 1)")
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(
                                                isFocused ? .black.opacity(0.65) : (isCurrent ? Color.accentColor : .white.opacity(0.5))
                                            )
                                            .frame(width: 44, alignment: .trailing)

                                        ChannelLogoBadge(
                                            url: item.historyTags?.imageURL.flatMap(URL.init(string:)),
                                            width: 44,
                                            height: 30,
                                            cornerRadius: 7
                                        )

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title)
                                                .font(.system(size: 20, weight: .semibold))
                                                .foregroundStyle(isFocused ? .black : .white)
                                                .lineLimit(1)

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
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            isFocused
                                                ? Color.white
                                                : (isCurrent ? Color.accentColor.opacity(0.24) : Color.white.opacity(0.06))
                                        )
                                )
                                .id(idx)
                                .focused($focusedIndex, equals: idx)
                                .onAppear {
                                    if let sid { epgService.requestIfNeeded(streamId: sid) }
                                }
                            }
                        }
                        .padding(.horizontal, 24)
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
            .frame(width: 680)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.75))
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

    func makeUIView(context: Context) -> MPVVideoView {
        MPVVideoView(player: player)
    }

    func updateUIView(_ uiView: MPVVideoView, context: Context) {
        uiView.updateDisplayCriteria(
            refreshRate: streamFPS,
            width: videoWidth,
            height: videoHeight
        )
    }

    /// Runs synchronously when SwiftUI removes the view from the hierarchy.
    /// Must invalidate the display link *before* the MPVPlayer disposes its
    /// render context, otherwise a pending tick reads a freed pointer and crashes.
    static func dismantleUIView(_ uiView: MPVVideoView, coordinator: ()) {
        uiView.teardown()
    }
}
