import SwiftUI
import GRDB

struct LiveTVTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @State private var playingQueue: PlayableLiveQueue?

    var body: some View {
        CategoryListView(
            categories: contentStore.liveCategories,
            itemsForCategory: { contentStore.liveStreamsByCategoryId[$0.id] ?? [] },
            cardWidth: 360,
            emptyTitle: L("live.empty"),
            emptyIcon: "tv.slash",
            shelfEmptyMessage: L("live.empty"),
            isLoading: !contentStore.streamsLoaded,
            header: {
                ContinueWatchingShelf(playlist: playlist, typeFilter: "live") { item in
                    Task { await resumeFromHistory(item) }
                }
            }
        ) { (item: LiveStreamWithCategory) in
            ChannelCard(
                title: item.stream.name,
                subtitle: nil,
                imageURL: item.stream.streamIcon.flatMap(URL.init(string:))
            ) {
                startPlayback(stream: item.stream)
            }
        }
        .navigationTitle(L("dashboard.live"))
        .fullScreenCover(item: $playingQueue) { session in
            PlayerView(items: session.items, startIndex: session.startIndex)
        }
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

    private func startPlayback(stream: DBLiveStream) {
        // Build the full category channel queue so Siri Remote Up/Down zapping and
        // the in-player channel drawer work seamlessly across the active category.
        let categoryStreams: [DBLiveStream]
        if let catId = stream.categoryId,
           let list = contentStore.liveStreamsByCategoryId[catId],
           !list.isEmpty {
            categoryStreams = list.map(\.stream)
        } else if let fallback = contentStore.liveStreamsByCategoryId.values
            .first(where: { $0.contains(where: { $0.stream.streamId == stream.streamId }) }) {
            categoryStreams = fallback.map(\.stream)
        } else {
            categoryStreams = [stream]
        }

        var items: [PlayableItem] = []
        var targetIndex = 0
        for candidate in categoryStreams {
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

    @MainActor
    private func resumeFromHistory(_ item: DBWatchHistory) async {
        guard let streamIdInt = Int(item.streamId) else { return }
        do {
            let stream = try await AppDatabase.shared.read { db in
                try DBLiveStream
                    .filter(Column("streamId") == streamIdInt && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }
            if let stream {
                startPlayback(stream: stream)
            } else {
                // Orphaned history — drop the stale row.
                try? await AppDatabase.shared.write { db in try db.execute(
                    sql: "DELETE FROM watchHistory WHERE id = ?",
                    arguments: [item.id]
                ) }
            }
        } catch {
            print("[LiveTab] resumeFromHistory failed: \(error)")
        }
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
