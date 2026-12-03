import GRDB
import SwiftUI

struct LiveTVTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var epgMappingStore = TVEPGMappingStore.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @ObservedObject private var playback = TVPlaybackCoordinator.shared

    @State private var selectedCategoryId: String?
    @State private var focusedChannelId: String?
    @State private var epgMappingTarget: EPGChannelMappingTarget?

    @FocusState private var focusedCategoryItem: String?
    @FocusState private var focusedRowId: String?

    static let favoritesCategoryId = "__tv_favorites__"
    static let allCategoryId = "__tv_all__"

    private var favoriteStreams: [LiveStreamWithCategory] {
        guard !favoritesStore.liveIds.isEmpty else { return [] }
        return contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }
    }

    struct SidebarCategory: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
        let icon: String?
    }

    private var sidebarCategories: [SidebarCategory] {
        Self.buildCategories(
            liveCategories: contentStore.liveCategories,
            liveStreams: contentStore.liveStreams,
            streamsByCategoryId: contentStore.liveStreamsByCategoryId,
            favoriteCount: favoriteStreams.count
        )
    }

    static func buildCategories(
        liveCategories: [DBCategory],
        liveStreams: [LiveStreamWithCategory],
        streamsByCategoryId: [String: [LiveStreamWithCategory]],
        favoriteCount: Int
    ) -> [SidebarCategory] {
        var list: [SidebarCategory] = [
            // Favorites is ALWAYS pinned at the very top as the first category
            .init(
                id: favoritesCategoryId,
                title: L("favorites.title"),
                count: favoriteCount,
                icon: "heart.fill"
            )
        ]
        for cat in liveCategories {
            let count = streamsByCategoryId[cat.id]?.count ?? 0
            list.append(.init(id: cat.id, title: cat.name, count: count, icon: nil))
        }
        if !liveStreams.isEmpty {
            list.append(.init(
                id: allCategoryId,
                title: L("category.all_live"),
                count: liveStreams.count,
                icon: "tv"
            ))
        }
        return list
    }

    private var defaultInitialCategoryId: String? {
        if !favoriteStreams.isEmpty {
            return Self.favoritesCategoryId
        }
        return sidebarCategories.dropFirst().first?.id ?? sidebarCategories.first?.id
    }

    private var effectiveCategoryId: String? {
        if let selectedCategoryId,
           sidebarCategories.contains(where: { $0.id == selectedCategoryId }) {
            return selectedCategoryId
        }
        return defaultInitialCategoryId
    }

    private var activeStreams: [LiveStreamWithCategory] {
        guard let catId = effectiveCategoryId else { return [] }
        if catId == Self.favoritesCategoryId {
            return favoriteStreams
        }
        if catId == Self.allCategoryId {
            return contentStore.liveStreams
        }
        return contentStore.liveStreamsByCategoryId[catId] ?? []
    }

    private var activeCategoryTitle: String {
        guard let catId = effectiveCategoryId else { return L("dashboard.live") }
        return sidebarCategories.first(where: { $0.id == catId })?.title ?? L("dashboard.live")
    }

    private var highlightedItem: LiveStreamWithCategory? {
        if let focusedChannelId,
           let match = activeStreams.first(where: { $0.id == focusedChannelId }) {
            return match
        }
        return activeStreams.first
    }

    var body: some View {
        let _ = epgMappingStore.version
        Group {
            if !contentStore.streamsLoaded {
                VStack(spacing: 20) {
                    ProgressView().controlSize(.large)
                    Text(L("dashboard.live"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if contentStore.liveStreams.isEmpty {
                EmptyStateView(icon: "tv.slash", message: L("live.empty"))
            } else {
                twoColumnBody
            }
        }
        .onAppear {
            if selectedCategoryId == nil {
                selectedCategoryId = defaultInitialCategoryId
            }
            prefetchInitialEPG()
        }
        .onChange(of: effectiveCategoryId) { _, _ in
            focusedChannelId = activeStreams.first?.id
            prefetchInitialEPG()
        }
        .onChange(of: focusedRowId) { _, newValue in
            if let newValue {
                focusedChannelId = newValue
                if let item = activeStreams.first(where: { $0.id == newValue }) {
                    epgService.requestIfNeeded(streamId: item.stream.streamId)
                }
            }
        }
        .fullScreenCover(item: $epgMappingTarget) { target in
            EPGChannelMappingSheet(target: target) {
                epgMappingTarget = nil
            }
        }
    }

    // MARK: - 2-Column Compact List (TiviMate speed + Apple Glass)

    private var twoColumnBody: some View {
        HStack(alignment: .top, spacing: 24) {
            // Left Column: Crisp Compact Categories List (Favorites pinned #1)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("tv.live.categories"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Text("\(sidebarCategories.count)")
                        .font(.system(size: 15, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(sidebarCategories) { cat in
                            let isSelected = cat.id == effectiveCategoryId
                            let isFocused = focusedCategoryItem == cat.id
                            Button {
                                selectedCategoryId = cat.id
                            } label: {
                                HStack(spacing: 9) {
                                    Capsule()
                                        .fill(isSelected && !isFocused ? Color.accentColor : Color.clear)
                                        .frame(width: 3, height: 18)

                                    if let icon = cat.icon {
                                        Image(systemName: icon)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(
                                                isFocused
                                                    ? .black
                                                    : (cat.id == Self.favoritesCategoryId ? .pink : .white.opacity(0.78))
                                            )
                                    }

                                    Text(cat.title)
                                        .font(.system(size: 19, weight: isSelected || isFocused ? .semibold : .regular))
                                        .foregroundStyle(
                                            isFocused ? .black : (isSelected ? .white : .white.opacity(0.72))
                                        )
                                        .lineLimit(1)

                                    Spacer(minLength: 6)

                                    Text("\(cat.count)")
                                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                                        .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.4))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(
                                            isFocused
                                                ? Color.white
                                                : (isSelected ? Color.white.opacity(0.13) : Color.clear)
                                        )
                                )
                            }
                            .buttonStyle(AppleTVFlatButtonStyle())
                            .scaleEffect(isFocused ? 1.015 : 1.0)
                            .animation(.easeOut(duration: 0.13), value: isFocused)
                            .focused($focusedCategoryItem, equals: cat.id)
                            .onChange(of: focusedCategoryItem) { _, focused in
                                if focused == cat.id && selectedCategoryId != cat.id {
                                    selectedCategoryId = cat.id
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .padding(.bottom, 28)
                }
            }
            .frame(width: 328)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.black.opacity(0.36))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                    )
            )
            .focusSection()

            // Right Column: Focused Channel EPG Header + Compact Channel Rows
            VStack(alignment: .leading, spacing: 16) {
                focusedEPGHeader

                if activeStreams.isEmpty && effectiveCategoryId == Self.favoritesCategoryId {
                    VStack(spacing: 16) {
                        Image(systemName: "heart")
                            .font(.system(size: 54))
                            .foregroundStyle(.pink.opacity(0.65))
                        Text(L("favorites.empty.live"))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L("tv.favorites.empty_channels_hint"))
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.62))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 620)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 8) {
                                ForEach(Array(activeStreams.enumerated()), id: \.element.id) { idx, item in
                                    let sid = item.stream.streamId
                                    let logo = item.stream.streamIcon.flatMap(URL.init(string:))
                                    LiveChannelRow(
                                        index: idx + 1,
                                        name: item.stream.name,
                                        logoURL: logo,
                                        epg: epgService.snapshot(for: sid),
                                        isFavorite: favoritesStore.isFavorite(streamId: sid, type: "live"),
                                        isFocused: focusedRowId == item.id,
                                        action: {
                                            startPlayback(stream: item.stream, in: activeStreams.map(\.stream))
                                        },
                                        onToggleFavorite: {
                                            favoritesStore.toggle(
                                                playlistId: playlist.id,
                                                streamId: sid,
                                                type: "live",
                                                title: item.stream.name
                                            )
                                        },
                                        onMatchEPG: (playlist.kind == .xtream || epgService.hasCustomXMLTVConfigured) ? {
                                            epgMappingTarget = EPGChannelMappingTarget(
                                                streamId: sid,
                                                channelName: item.stream.name,
                                                logoURL: logo
                                            )
                                        } : nil
                                    )
                                    .id(item.id)
                                    .focused($focusedRowId, equals: item.id)
                                    .onMoveCommand { dir in
                                        guard activeStreams.count > 1 else { return }
                                        if dir == .down && idx == activeStreams.count - 1,
                                           let firstId = activeStreams.first?.id {
                                            focusedRowId = firstId
                                            withAnimation(.easeOut(duration: 0.2)) {
                                                proxy.scrollTo(firstId, anchor: .top)
                                            }
                                        } else if dir == .up && idx == 0 && playback.liveSession == nil,
                                                  let lastId = activeStreams.last?.id {
                                            focusedRowId = lastId
                                            withAnimation(.easeOut(duration: 0.2)) {
                                                proxy.scrollTo(lastId, anchor: .bottom)
                                            }
                                        }
                                    }
                                    .onAppear {
                                        epgService.requestIfNeeded(streamId: sid)
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.top, 4)
                            .padding(.bottom, 48)
                        }
                    }
                    .focusSection()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 22)
    }

    // MARK: - Focused Channel Now & Next EPG Summary Bar

    @ViewBuilder
    private var focusedEPGHeader: some View {
        if let item = highlightedItem {
            let sid = item.stream.streamId
            let epg = epgService.snapshot(for: sid)

            HStack(spacing: 16) {
                ChannelLogoBadge(
                    url: item.stream.streamIcon.flatMap(URL.init(string:)),
                    width: 56,
                    height: 38,
                    cornerRadius: 10
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Text(item.stream.name)
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(activeCategoryTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())

                        if let current = epg?.current {
                            Text(current.timeRangeText)
                                .font(.system(size: 15, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }

                    if let current = epg?.current {
                        HStack(spacing: 12) {
                            Text(current.title)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)

                            if let next = epg?.next {
                                Text("·")
                                    .foregroundStyle(.white.opacity(0.4))
                                Text("\(L("tv.epg.next_prefix")): \(next.title)")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                        }

                        EPGProgressBar(progress: current.progress(), height: 4)
                            .frame(maxWidth: 420)
                            .padding(.top, 2)
                    } else {
                        Text(L("tv.epg.no_program"))
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }

                Spacer(minLength: 12)

                Text(L("tv.live.shortcut_hint"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.black.opacity(0.32))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    )
            )
        }
    }

    // MARK: - Playback & EPG Prefetch

    private func prefetchInitialEPG() {
        let ids = activeStreams.prefix(12).map(\.stream.streamId)
        epgService.prefetch(streamIds: ids)
    }

    private func buildPlayableItem(for stream: DBLiveStream) -> PlayableItem? {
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

    private func startPlayback(stream: DBLiveStream, in queueStreams: [DBLiveStream]) {
        let source = queueStreams.isEmpty ? [stream] : queueStreams
        var items: [PlayableItem] = []
        var targetIndex = 0
        for candidate in source {
            guard let playable = buildPlayableItem(for: candidate) else { continue }
            if candidate.streamId == stream.streamId {
                targetIndex = items.count
            }
            items.append(playable)
        }
        if items.isEmpty, let single = buildPlayableItem(for: stream) {
            items = [single]
            targetIndex = 0
        }
        guard !items.isEmpty else { return }
        playback.playLive(items: items, startIndex: targetIndex, categoryId: effectiveCategoryId)
    }
}

// MARK: - TV Guide / Program Schedule Tab ("Yayın Akışı")

struct TVGuideTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var epgMappingStore = TVEPGMappingStore.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @ObservedObject private var playback = TVPlaybackCoordinator.shared

    @State private var selectedCategoryId: String?
    @State private var focusedChannelId: String?
    @State private var epgMappingTarget: EPGChannelMappingTarget?

    @FocusState private var focusedCategoryItem: String?
    @FocusState private var focusedChannelRowId: String?
    @FocusState private var focusedAction: GuideDetailAction?
    @FocusState private var focusedProgramId: String?

    private enum GuideDetailAction: Hashable {
        case watch, favorite, matchEPG
    }

    private var favoriteStreams: [LiveStreamWithCategory] {
        guard !favoritesStore.liveIds.isEmpty else { return [] }
        return contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }
    }

    private var categories: [LiveTVTabView.SidebarCategory] {
        LiveTVTabView.buildCategories(
            liveCategories: contentStore.liveCategories,
            liveStreams: contentStore.liveStreams,
            streamsByCategoryId: contentStore.liveStreamsByCategoryId,
            favoriteCount: favoriteStreams.count
        )
    }

    private var defaultInitialCategoryId: String? {
        if !favoriteStreams.isEmpty {
            return LiveTVTabView.favoritesCategoryId
        }
        return categories.dropFirst().first?.id ?? categories.first?.id
    }

    private var effectiveCategoryId: String? {
        if let selectedCategoryId,
           categories.contains(where: { $0.id == selectedCategoryId }) {
            return selectedCategoryId
        }
        return defaultInitialCategoryId
    }

    private var activeStreams: [LiveStreamWithCategory] {
        guard let catId = effectiveCategoryId else { return [] }
        if catId == LiveTVTabView.favoritesCategoryId {
            return favoriteStreams
        }
        if catId == LiveTVTabView.allCategoryId {
            return contentStore.liveStreams
        }
        return contentStore.liveStreamsByCategoryId[catId] ?? []
    }

    private var selectedChannel: LiveStreamWithCategory? {
        if let focusedChannelId,
           let match = activeStreams.first(where: { $0.id == focusedChannelId }) {
            return match
        }
        return activeStreams.first
    }

    var body: some View {
        let _ = epgMappingStore.version
        Group {
            if !contentStore.streamsLoaded {
                VStack(spacing: 20) {
                    ProgressView().controlSize(.large)
                    Text(L("tv.tab.guide"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if contentStore.liveStreams.isEmpty {
                EmptyStateView(icon: "calendar.badge.exclamationmark", message: L("live.empty"))
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    categoryStrip
                        .focusSection()

                    HStack(alignment: .top, spacing: 24) {
                        channelsScheduleColumn
                            .frame(maxWidth: .infinity)
                            .focusSection()

                        if let channel = selectedChannel {
                            channelDetailSchedulePanel(for: channel)
                                .frame(width: 660)
                                .focusSection()
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 22)
                }
                .padding(.top, 16)
            }
        }
        .onAppear {
            if selectedCategoryId == nil {
                selectedCategoryId = defaultInitialCategoryId
            }
            prefetchEPG()
        }
        .onChange(of: effectiveCategoryId) { _, _ in
            focusedChannelId = activeStreams.first?.id
            prefetchEPG()
        }
        .onChange(of: focusedChannelRowId) { _, newValue in
            if let newValue {
                focusedChannelId = newValue
                if let item = activeStreams.first(where: { $0.id == newValue }) {
                    epgService.requestIfNeeded(streamId: item.stream.streamId)
                }
            }
        }
        .fullScreenCover(item: $epgMappingTarget) { target in
            EPGChannelMappingSheet(target: target) {
                epgMappingTarget = nil
            }
        }
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(categories) { cat in
                    let isSelected = cat.id == effectiveCategoryId
                    let isFocused = focusedCategoryItem == cat.id
                    Button {
                        selectedCategoryId = cat.id
                    } label: {
                        HStack(spacing: 7) {
                            if let icon = cat.icon {
                                Image(systemName: icon)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(
                                        isFocused ? .black : (cat.id == LiveTVTabView.favoritesCategoryId ? .pink : .white)
                                    )
                            }
                            Text(cat.title)
                                .font(.system(size: 18, weight: isSelected || isFocused ? .semibold : .medium))
                                .foregroundStyle(isFocused ? .black : .white)
                            Text("\(cat.count)")
                                .font(.system(size: 14).monospacedDigit())
                                .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.5))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(
                                    isFocused
                                        ? Color.white
                                        : (isSelected ? Color.white.opacity(0.22) : Color.white.opacity(0.08))
                                )
                        )
                    }
                    .buttonStyle(AppleTVFlatButtonStyle())
                    .scaleEffect(isFocused ? 1.03 : 1.0)
                    .animation(.easeOut(duration: 0.13), value: isFocused)
                    .focused($focusedCategoryItem, equals: cat.id)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 4)
        }
    }

    private var channelsScheduleColumn: some View {
        Group {
            if activeStreams.isEmpty && effectiveCategoryId == LiveTVTabView.favoritesCategoryId {
                VStack(spacing: 16) {
                    Image(systemName: "heart")
                        .font(.system(size: 54))
                        .foregroundStyle(.pink.opacity(0.65))
                    Text(L("favorites.empty.live"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(L("tv.favorites.empty_channels_hint"))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(activeStreams) { item in
                            let sid = item.stream.streamId
                            let epg = epgService.snapshot(for: sid)
                            let isFav = favoritesStore.isFavorite(streamId: sid, type: "live")
                            let isFocused = focusedChannelRowId == item.id
                            let isSelected = selectedChannel?.id == item.id
                            let logo = item.stream.streamIcon.flatMap(URL.init(string:))

                            Button {
                                startPlayback(stream: item.stream)
                            } label: {
                                HStack(spacing: 14) {
                                    ChannelLogoBadge(url: logo, width: 50, height: 36, cornerRadius: 8)

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(item.stream.name)
                                                .font(.system(size: 20, weight: .bold))
                                                .foregroundStyle(isFocused ? .black : .white)
                                                .lineLimit(1)

                                            if isFav {
                                                Image(systemName: "heart.fill")
                                                    .font(.system(size: 13, weight: .bold))
                                                    .foregroundStyle(isFocused ? .red : .pink)
                                            }

                                            Spacer(minLength: 8)

                                            if let current = epg?.current {
                                                Text(current.timeRangeText)
                                                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.55))
                                            }
                                        }

                                        if let current = epg?.current {
                                            Text(current.title)
                                                .font(.system(size: 17, weight: .semibold))
                                                .foregroundStyle(isFocused ? .black.opacity(0.85) : .white.opacity(0.9))
                                                .lineLimit(1)

                                            EPGProgressBar(
                                                progress: current.progress(),
                                                height: 3,
                                                trackColor: isFocused ? .black.opacity(0.16) : .white.opacity(0.16)
                                            )
                                        } else {
                                            Text(L("tv.epg.no_program"))
                                                .font(.system(size: 15))
                                                .foregroundStyle(isFocused ? .black.opacity(0.55) : .white.opacity(0.42))
                                        }

                                        if let upcoming = epg?.upcoming, !upcoming.isEmpty {
                                            let preview = upcoming.prefix(2)
                                                .map { "\($0.startTimeText) \($0.title)" }
                                                .joined(separator: "  ·  ")
                                            Text(preview)
                                                .font(.system(size: 14))
                                                .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.55))
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .fill(
                                            isFocused
                                                ? Color.white
                                                : (isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.06))
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .strokeBorder(
                                            isFocused ? Color.white : (isSelected ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.08)),
                                            lineWidth: isFocused ? 0 : 1
                                        )
                                )
                            }
                            .buttonStyle(AppleTVFlatButtonStyle())
                            .scaleEffect(isFocused ? 1.012 : 1.0)
                            .animation(.easeOut(duration: 0.13), value: isFocused)
                            .focused($focusedChannelRowId, equals: item.id)
                            .onPlayPauseCommand {
                                favoritesStore.toggle(
                                    playlistId: playlist.id,
                                    streamId: sid,
                                    type: "live",
                                    title: item.stream.name
                                )
                            }
                            .contextMenu {
                                Button {
                                    favoritesStore.toggle(
                                        playlistId: playlist.id,
                                        streamId: sid,
                                        type: "live",
                                        title: item.stream.name
                                    )
                                } label: {
                                    Label(
                                        isFav ? L("favorites.remove") : L("favorites.add"),
                                        systemImage: isFav ? "heart.slash" : "heart"
                                    )
                                }
                                if playlist.kind == .xtream || epgService.hasCustomXMLTVConfigured {
                                    Button {
                                        epgMappingTarget = EPGChannelMappingTarget(
                                            streamId: sid,
                                            channelName: item.stream.name,
                                            logoURL: logo
                                        )
                                    } label: {
                                        Label(L("tv.epg.match_channel"), systemImage: "calendar.badge.clock")
                                    }
                                }
                            }
                            .onAppear {
                                epgService.requestIfNeeded(streamId: sid)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                    .padding(.bottom, 40)
                }
            }
        }
    }

    private func channelDetailSchedulePanel(for item: LiveStreamWithCategory) -> some View {
        let sid = item.stream.streamId
        let epg = epgService.snapshot(for: sid)
        let isFav = favoritesStore.isFavorite(streamId: sid, type: "live")
        let logo = item.stream.streamIcon.flatMap(URL.init(string:))

        return VStack(alignment: .leading, spacing: 18) {
            // Channel Header
            HStack(spacing: 14) {
                ChannelLogoBadge(url: logo, width: 62, height: 42, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.stream.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !item.categoryName.isEmpty {
                        Text(item.categoryName)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
            }

            // Quick Action Row: Watch, Favorite, Match EPG
            HStack(spacing: 12) {
                guideActionPill(
                    title: L("detail.watch"),
                    icon: "play.fill",
                    isActive: true,
                    tag: .watch
                ) {
                    startPlayback(stream: item.stream)
                }

                guideActionPill(
                    title: isFav ? L("favorites.remove") : L("favorites.add"),
                    icon: isFav ? "heart.fill" : "heart",
                    isActive: false,
                    iconTint: isFav ? .pink : .white,
                    tag: .favorite
                ) {
                    favoritesStore.toggle(
                        playlistId: playlist.id,
                        streamId: sid,
                        type: "live",
                        title: item.stream.name
                    )
                }

                if playlist.kind == .xtream || epgService.hasCustomXMLTVConfigured {
                    guideActionPill(
                        title: "EPG",
                        icon: "calendar.badge.clock",
                        isActive: false,
                        tag: .matchEPG
                    ) {
                        epgMappingTarget = EPGChannelMappingTarget(
                            streamId: sid,
                            channelName: item.stream.name,
                            logoURL: logo
                        )
                    }
                }
            }

            Divider().overlay(Color.white.opacity(0.10))

            // Scrollable Current + Upcoming Program Timeline
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if let current = epg?.current {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                Text(L("tv.guide.now_playing").uppercased())
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3)
                                    .background(Color.red.opacity(0.85), in: Capsule())

                                Text(current.timeRangeText)
                                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))

                                Spacer()

                                Text(L("tv.guide.remaining_min", current.remainingMinutes()))
                                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.6))
                            }

                            Text(current.title)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(.white)

                            EPGProgressBar(progress: current.progress(), height: 5)

                            if let desc = current.description, !desc.isEmpty {
                                Text(desc)
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(4)
                                    .padding(.top, 2)
                            }
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                    }

                    // Upcoming Programs List
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("tv.guide.upcoming"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))

                        if let upcoming = epg?.upcoming, !upcoming.isEmpty {
                            ForEach(upcoming) { program in
                                let isProgFocused = focusedProgramId == program.id
                                Button {
                                    startPlayback(stream: item.stream)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            Text(program.timeRangeText)
                                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                                .foregroundStyle(isProgFocused ? .black.opacity(0.75) : Color.accentColor)
                                                .frame(width: 122, alignment: .leading)

                                            Text(program.title)
                                                .font(.system(size: 18, weight: .semibold))
                                                .foregroundStyle(isProgFocused ? .black : .white)
                                                .lineLimit(2)
                                        }

                                        if let desc = program.description, !desc.isEmpty {
                                            Text(desc)
                                                .font(.system(size: 15))
                                                .foregroundStyle(isProgFocused ? .black.opacity(0.72) : .white.opacity(0.58))
                                                .lineLimit(isProgFocused ? 5 : 2)
                                                .padding(.leading, 132)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(isProgFocused ? Color.white : Color.white.opacity(0.05))
                                    )
                                }
                                .buttonStyle(AppleTVFlatButtonStyle())
                                .focused($focusedProgramId, equals: program.id)
                            }
                        } else if epg?.current == nil {
                            Text(L("tv.epg.no_program"))
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.5))
                                .padding(.vertical, 12)
                        } else {
                            Text(L("tv.guide.no_upcoming"))
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.5))
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .padding(22)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.black.opacity(0.38))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
        )
    }

    private func guideActionPill(
        title: String,
        icon: String,
        isActive: Bool,
        iconTint: Color = .white,
        tag: GuideDetailAction,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedAction == tag
        return Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : iconTint)
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : .white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(
                        isFocused
                            ? Color.white
                            : (isActive ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.12))
                    )
            )
        }
        .buttonStyle(AppleTVFlatButtonStyle())
        .scaleEffect(isFocused ? 1.04 : 1.0)
        .animation(.easeOut(duration: 0.13), value: isFocused)
        .focused($focusedAction, equals: tag)
    }

    private func prefetchEPG() {
        let ids = activeStreams.prefix(12).map(\.stream.streamId)
        epgService.prefetch(streamIds: ids)
    }

    private func startPlayback(stream: DBLiveStream) {
        let source = activeStreams.map(\.stream)
        var items: [PlayableItem] = []
        var targetIndex = 0
        for candidate in source {
            guard let url = XtreamURLBuilder.liveStream(playlist: playlist, stream: candidate) else { continue }
            if candidate.streamId == stream.streamId { targetIndex = items.count }
            let tags = WatchHistoryTags(
                playlistId: playlist.id,
                streamId: String(candidate.streamId),
                type: "live",
                seriesId: nil,
                title: candidate.name,
                secondaryTitle: nil,
                imageURL: candidate.streamIcon,
                containerExtension: nil
            )
            items.append(PlayableItem(url: url, title: candidate.name, historyTags: tags, resumeTimeMs: nil))
        }
        guard !items.isEmpty else { return }
        playback.playLive(items: items, startIndex: targetIndex, categoryId: effectiveCategoryId)
    }
}

struct PlayableLiveQueue: Identifiable {
    let id = UUID()
    let items: [PlayableItem]
    let startIndex: Int
    var categoryId: String? = nil
}

struct PlayableChannel: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    var tags: WatchHistoryTags? = nil
}
