import GRDB
import SwiftUI

struct LiveTVTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared

    @AppStorage("tv_live_layout_mode") private var layoutModeRaw: String = TVLiveLayoutMode.twoColumnList.rawValue

    @State private var selectedCategoryId: String?
    @State private var focusedChannelId: String?
    @State private var playingQueue: PlayableLiveQueue?

    @FocusState private var focusedCategoryItem: String?
    @FocusState private var focusedRowId: String?

    private static let favoritesCategoryId = "__tv_favorites__"
    private static let allCategoryId = "__tv_all__"

    private var layoutMode: TVLiveLayoutMode {
        TVLiveLayoutMode(rawValue: layoutModeRaw) ?? .twoColumnList
    }

    private var favoriteStreams: [LiveStreamWithCategory] {
        guard !favoritesStore.liveIds.isEmpty else { return [] }
        return contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }
    }

    private struct SidebarCategory: Identifiable, Hashable {
        let id: String
        let title: String
        let count: Int
        let icon: String?
    }

    private var sidebarCategories: [SidebarCategory] {
        var list: [SidebarCategory] = []
        let favs = favoriteStreams
        if !favs.isEmpty {
            list.append(.init(
                id: Self.favoritesCategoryId,
                title: L("favorites.title"),
                count: favs.count,
                icon: "heart.fill"
            ))
        }
        for cat in contentStore.liveCategories {
            let count = contentStore.liveStreamsByCategoryId[cat.id]?.count ?? 0
            list.append(.init(id: cat.id, title: cat.name, count: count, icon: nil))
        }
        if !contentStore.liveStreams.isEmpty {
            list.append(.init(
                id: Self.allCategoryId,
                title: L("category.all_live"),
                count: contentStore.liveStreams.count,
                icon: "tv"
            ))
        }
        return list
    }

    private var effectiveCategoryId: String? {
        if let selectedCategoryId,
           sidebarCategories.contains(where: { $0.id == selectedCategoryId }) {
            return selectedCategoryId
        }
        return sidebarCategories.first?.id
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
                switch layoutMode {
                case .twoColumnList:
                    twoColumnBody
                case .compactGrid:
                    compactGridBody
                }
            }
        }
        .onAppear {
            if selectedCategoryId == nil {
                selectedCategoryId = sidebarCategories.first?.id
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
        .fullScreenCover(item: $playingQueue) { session in
            PlayerView(items: session.items, startIndex: session.startIndex)
        }
    }

    // MARK: - Mode 1: 2-Column Compact List (TiviMate speed + Apple Glass)

    private var twoColumnBody: some View {
        HStack(alignment: .top, spacing: 26) {
            // Left Column: Categories
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(L("tv.live.categories"))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Text("\(sidebarCategories.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(sidebarCategories) { cat in
                            let isSelected = cat.id == effectiveCategoryId
                            let isFocused = focusedCategoryItem == cat.id
                            Button {
                                selectedCategoryId = cat.id
                            } label: {
                                HStack(spacing: 10) {
                                    if let icon = cat.icon {
                                        Image(systemName: icon)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(
                                                isFocused ? .black : (cat.id == Self.favoritesCategoryId ? .pink : .white.opacity(0.8))
                                            )
                                    }
                                    Text(cat.title)
                                        .font(.system(size: 20, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isFocused ? .black : (isSelected ? .white : .white.opacity(0.75)))
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text("\(cat.count)")
                                        .font(.system(size: 16, weight: .medium).monospacedDigit())
                                        .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.45))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            isFocused
                                                ? Color.white
                                                : (isSelected ? Color.white.opacity(0.16) : Color.clear)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .focused($focusedCategoryItem, equals: cat.id)
                            .onChange(of: focusedCategoryItem) { _, focused in
                                if focused == cat.id && selectedCategoryId != cat.id {
                                    selectedCategoryId = cat.id
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 30)
                }
            }
            .frame(width: 340)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(Color.black.opacity(0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    )
            )
            .focusSection()

            // Right Column: Focused Channel EPG Header + Compact Channel Rows
            VStack(alignment: .leading, spacing: 18) {
                focusedEPGHeader

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(activeStreams.enumerated()), id: \.element.id) { idx, item in
                            let sid = item.stream.streamId
                            LiveChannelRow(
                                index: idx + 1,
                                name: item.stream.name,
                                logoURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                                epg: epgService.snapshot(for: sid),
                                isFavorite: favoritesStore.isFavorite(streamId: sid, type: "live"),
                                isFocused: focusedRowId == item.id,
                                action: {
                                    startPlayback(stream: item.stream, in: activeStreams.map(\.stream))
                                },
                                onToggleFavorite: {
                                    favoritesStore.toggle(playlistId: playlist.id, streamId: sid, type: "live")
                                }
                            )
                            .focused($focusedRowId, equals: item.id)
                            .onAppear {
                                epgService.requestIfNeeded(streamId: sid)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 48)
                }
                .focusSection()
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
    }

    // MARK: - Mode 2: Compact Card Grid (Smaller than UHF)

    private var compactGridBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Horizontal Category Filter Pills (UHF style)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(sidebarCategories) { cat in
                        let isSelected = cat.id == effectiveCategoryId
                        let isFocused = focusedCategoryItem == cat.id
                        Button {
                            selectedCategoryId = cat.id
                        } label: {
                            HStack(spacing: 8) {
                                if let icon = cat.icon {
                                    Image(systemName: icon)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(
                                            isFocused ? .black : (cat.id == Self.favoritesCategoryId ? .pink : .white)
                                        )
                                }
                                Text(cat.title)
                                    .font(.system(size: 19, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isFocused ? .black : .white)
                                Text("\(cat.count)")
                                    .font(.system(size: 15).monospacedDigit())
                                    .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.55))
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(
                                Capsule()
                                    .fill(
                                        isFocused
                                            ? Color.white
                                            : (isSelected ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .focused($focusedCategoryItem, equals: cat.id)
                    }
                }
                .padding(.horizontal, 48)
                .padding(.vertical, 6)
            }
            .focusSection()

            // Slim EPG Now/Next Strip for focused card
            focusedEPGHeader
                .padding(.horizontal, 48)

            // High-density Compact Grid (208pt cards -> 5-6 columns)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 208, maximum: 230), spacing: 26, alignment: .top)],
                    alignment: .leading,
                    spacing: 28
                ) {
                    ForEach(activeStreams) { item in
                        let sid = item.stream.streamId
                        CompactChannelCard(
                            title: item.stream.name,
                            logoURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                            epg: epgService.snapshot(for: sid),
                            isFavorite: favoritesStore.isFavorite(streamId: sid, type: "live"),
                            cardWidth: 208,
                            action: {
                                startPlayback(stream: item.stream, in: activeStreams.map(\.stream))
                            },
                            onToggleFavorite: {
                                favoritesStore.toggle(playlistId: playlist.id, streamId: sid, type: "live")
                            }
                        )
                        .focused($focusedRowId, equals: item.id)
                        .onAppear {
                            epgService.requestIfNeeded(streamId: sid)
                        }
                    }
                }
                .padding(.horizontal, 48)
                .padding(.top, 8)
                .padding(.bottom, 50)
            }
            .focusSection()
        }
        .padding(.top, 16)
    }

    // MARK: - Focused Channel Now & Next EPG Summary Bar

    @ViewBuilder
    private var focusedEPGHeader: some View {
        if let item = highlightedItem {
            let sid = item.stream.streamId
            let epg = epgService.snapshot(for: sid)

            HStack(spacing: 18) {
                ChannelLogoBadge(
                    url: item.stream.streamIcon.flatMap(URL.init(string:)),
                    width: 60,
                    height: 42,
                    cornerRadius: 10
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text(item.stream.name)
                            .font(.system(size: 24, weight: .bold))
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
                        HStack(spacing: 14) {
                            Text(current.title)
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)

                            if let next = epg?.next {
                                Text("·")
                                    .foregroundStyle(.white.opacity(0.4))
                                Text("\(L("tv.epg.next_prefix")): \(next.title)")
                                    .font(.system(size: 17))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                        }

                        EPGProgressBar(progress: current.progress(), height: 4)
                            .frame(maxWidth: 420)
                            .padding(.top, 2)
                    } else {
                        Text(L("tv.epg.no_program"))
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.black.opacity(0.32))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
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
        playingQueue = PlayableLiveQueue(items: items, startIndex: targetIndex)
    }
}

struct PlayableLiveQueue: Identifiable {
    let id = UUID()
    let items: [PlayableItem]
    let startIndex: Int
}

struct PlayableChannel: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    var tags: WatchHistoryTags? = nil
}
