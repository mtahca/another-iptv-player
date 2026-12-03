import GRDB
import SwiftUI

struct DashboardView: View {
    let playlist: Playlist
    let onSwitchPlaylist: () -> Void

    @StateObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared

    @AppStorage("dashboard_selected_tab_v2") private var savedTab: Int = 0
    @State private var selectedTab: Int = 0

    private var tabBinding: Binding<Int> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                selectedTab = newTab
                if newTab != 1 && newTab != 6 { savedTab = newTab }
            }
        )
    }

    private var isInitialLoading: Bool {
        contentStore.isLoading && contentStore.activePlaylistId == playlist.id
    }

    var body: some View {
        ZStack {
            // Subtle Apple TV dark obsidian gradient backdrop
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if isInitialLoading {
                loadingOverlay
            } else {
                TabView(selection: tabBinding) {
                    Tab(L("tv.tab.home"), systemImage: "house", value: 0) {
                        NavigationStack {
                            HomeTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("dashboard.search"), systemImage: "magnifyingglass", value: 1, role: .search) {
                        NavigationStack {
                            SearchTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("favorites.title"), systemImage: "heart", value: 2) {
                        NavigationStack {
                            FavoritesTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("dashboard.live"), systemImage: "dot.radiowaves.left.and.right", value: 3) {
                        NavigationStack {
                            LiveTVTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("dashboard.movies"), systemImage: "film", value: 4) {
                        NavigationStack {
                            MoviesTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("dashboard.series"), systemImage: "play.tv", value: 5) {
                        NavigationStack {
                            SeriesTabView(playlist: playlist)
                                .environmentObject(contentStore)
                        }
                    }

                    Tab(L("dashboard.settings"), systemImage: "gearshape", value: 6) {
                        NavigationStack {
                            SettingsTabView(playlist: playlist, onSwitchPlaylist: onSwitchPlaylist)
                                .environmentObject(contentStore)
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
            }
        }
        .task {
            selectedTab = savedTab
        }
        .task(id: playlist.id) {
            epgService.configure(playlist: playlist)
            await favoritesStore.load(playlistId: playlist.id, force: true)
            await contentStore.loadPlaylist(playlist)
            epgService.indexCatalog(liveStreams: contentStore.liveStreams)
        }
        .onChange(of: contentStore.liveStreams.count) { _, _ in
            epgService.indexCatalog(liveStreams: contentStore.liveStreams)
        }
        .alert(L("loading.error.title"), isPresented: Binding(
            get: {
                contentStore.loadError != nil
                    && contentStore.activePlaylistId == playlist.id
                    && !contentStore.isLoading
            },
            set: { if !$0 { contentStore.loadError = nil } }
        )) {
            Button(L("common.ok")) {
                contentStore.loadError = nil
            }
            Button(L("common.try_again")) {
                contentStore.loadError = nil
                Task { await contentStore.loadPlaylist(playlist) }
            }
        } message: {
            Text(contentStore.loadError ?? "")
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 24) {
            ProgressView()
                .controlSize(.large)
            if let msg = contentStore.loadingMessage {
                Text(msg)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Clean Apple TV Home Tab (UHF-inspired: Continue Watching + Favorites)

private struct HomeTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @ObservedObject private var epgService = TVEPGService.shared

    @State private var playingQueue: PlayableLiveQueue?
    @State private var selectedMovie: DBVODStream?
    @State private var selectedSeries: DBSeries?

    private var favoriteChannels: [LiveStreamWithCategory] {
        guard !favoritesStore.liveIds.isEmpty else { return [] }
        return contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }
    }

    private var favoriteMovies: [VODWithCategory] {
        guard !favoritesStore.vodIds.isEmpty else { return [] }
        return contentStore.vodStreams.filter { favoritesStore.vodIds.contains($0.stream.streamId) }
    }

    private var favoriteSeries: [SeriesWithCategory] {
        guard !favoritesStore.seriesIds.isEmpty else { return [] }
        return contentStore.seriesItems.filter { favoritesStore.seriesIds.contains($0.series.seriesId) }
    }

    private var quickLiveChannels: [LiveStreamWithCategory] {
        Array(contentStore.liveStreams.prefix(16))
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 36) {
                headerBar

                // Continue Watching (Live + Movies + Series, respecting category exclusions)
                ContinueWatchingShelf(playlist: playlist, typeFilter: nil) { item in
                    Task { await openContinueWatching(item) }
                }

                // Favorite Live Channels (extra-compact cards with live EPG)
                if !favoriteChannels.isEmpty {
                    channelShelf(
                        title: L("tv.home.favorite_channels"),
                        items: favoriteChannels
                    )
                }

                // Favorite Movies
                if !favoriteMovies.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        sectionHeader(L("tv.home.favorite_movies"), count: favoriteMovies.count)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 28) {
                                ForEach(favoriteMovies) { item in
                                    PosterCard(
                                        title: item.stream.name,
                                        subtitle: item.categoryName,
                                        imageURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                                        posterWidth: 210,
                                        isFavorite: true,
                                        action: { selectedMovie = item.stream },
                                        onToggleFavorite: {
                                            favoritesStore.toggle(playlistId: playlist.id, streamId: item.stream.streamId, type: "vod")
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 60)
                            .padding(.vertical, 14)
                        }
                    }
                    .focusSection()
                }

                // Favorite Series
                if !favoriteSeries.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        sectionHeader(L("tv.home.favorite_series"), count: favoriteSeries.count)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 28) {
                                ForEach(favoriteSeries) { item in
                                    PosterCard(
                                        title: item.series.name,
                                        subtitle: item.categoryName,
                                        imageURL: item.series.cover.flatMap(URL.init(string:)),
                                        posterWidth: 210,
                                        isFavorite: true,
                                        action: { selectedSeries = item.series },
                                        onToggleFavorite: {
                                            favoritesStore.toggle(playlistId: playlist.id, streamId: item.series.seriesId, type: "series")
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 60)
                            .padding(.vertical, 14)
                        }
                    }
                    .focusSection()
                }

                // Quick Live TV preview when user has no favorites yet so Home feels immediately useful
                if favoriteChannels.isEmpty && !quickLiveChannels.isEmpty {
                    channelShelf(
                        title: L("tv.home.quick_live"),
                        items: quickLiveChannels
                    )
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 64)
        }
        .fullScreenCover(item: $playingQueue) { session in
            PlayerView(items: session.items, startIndex: session.startIndex)
        }
        .fullScreenCover(item: $selectedMovie) { movie in
            NavigationStack {
                MovieDetailView(playlist: playlist, movie: movie)
            }
        }
        .fullScreenCover(item: $selectedSeries) { series in
            NavigationStack {
                SeriesDetailView(playlist: playlist, series: series)
            }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 18) {
            Text("Odin Stream")
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            Text(playlist.name)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10), in: Capsule())

            Spacer()

            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Self.clockString(for: context.date))
                    .font(.system(size: 28, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 60)
        .padding(.bottom, 4)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
            Text("\(count)")
                .font(.title3.monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
            Spacer()
        }
        .padding(.horizontal, 60)
    }

    private func channelShelf(title: String, items: [LiveStreamWithCategory]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader(title, count: items.count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 24) {
                    ForEach(items) { item in
                        let sid = item.stream.streamId
                        CompactChannelCard(
                            title: item.stream.name,
                            logoURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                            epg: epgService.snapshot(for: sid),
                            isFavorite: favoritesStore.isFavorite(streamId: sid, type: "live"),
                            cardWidth: 204,
                            action: {
                                startLivePlayback(stream: item.stream, in: items.map(\.stream))
                            },
                            onToggleFavorite: {
                                favoritesStore.toggle(playlistId: playlist.id, streamId: sid, type: "live")
                            }
                        )
                        .onAppear {
                            epgService.requestIfNeeded(streamId: sid)
                        }
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 12)
            }
        }
        .focusSection()
    }

    private func startLivePlayback(stream: DBLiveStream, in queueStreams: [DBLiveStream]) {
        var items: [PlayableItem] = []
        var targetIndex = 0
        for candidate in queueStreams {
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
        playingQueue = PlayableLiveQueue(items: items, startIndex: targetIndex)
    }

    @MainActor
    private func openContinueWatching(_ item: DBWatchHistory) async {
        switch item.type {
        case "live":
            guard let sid = Int(item.streamId) else { return }
            if let stream = contentStore.liveStreams.first(where: { $0.stream.streamId == sid })?.stream {
                let categoryList: [DBLiveStream]
                if let catId = stream.categoryId,
                   let list = contentStore.liveStreamsByCategoryId[catId], !list.isEmpty {
                    categoryList = list.map(\.stream)
                } else {
                    categoryList = [stream]
                }
                startLivePlayback(stream: stream, in: categoryList)
            }
        case "vod":
            guard let sid = Int(item.streamId) else { return }
            let movie = try? await AppDatabase.shared.read { db in
                try DBVODStream
                    .filter(Column("streamId") == sid && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }
            if let movie { selectedMovie = movie }
        case "series":
            let key = (item.seriesId?.isEmpty == false) ? item.seriesId! : item.streamId
            guard let sid = Int(key) else { return }
            let series = try? await AppDatabase.shared.read { db in
                try DBSeries
                    .filter(Column("seriesId") == sid && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }
            if let series { selectedSeries = series }
        default:
            break
        }
    }

    private static func clockString(for date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }
}

// MARK: - Favorites Tab (Live Channels + Movies + Series)

private struct FavoritesTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @ObservedObject private var epgService = TVEPGService.shared

    @State private var playingQueue: PlayableLiveQueue?
    @State private var selectedMovie: DBVODStream?
    @State private var selectedSeries: DBSeries?

    private var favoriteChannels: [LiveStreamWithCategory] {
        contentStore.liveStreams.filter { favoritesStore.liveIds.contains($0.stream.streamId) }
    }

    private var favoriteMovies: [VODWithCategory] {
        contentStore.vodStreams.filter { favoritesStore.vodIds.contains($0.stream.streamId) }
    }

    private var favoriteSeries: [SeriesWithCategory] {
        contentStore.seriesItems.filter { favoritesStore.seriesIds.contains($0.series.seriesId) }
    }

    private var isEmpty: Bool {
        favoriteChannels.isEmpty && favoriteMovies.isEmpty && favoriteSeries.isEmpty
    }

    var body: some View {
        Group {
            if isEmpty {
                VStack(spacing: 18) {
                    Image(systemName: "heart")
                        .font(.system(size: 64))
                        .foregroundStyle(.tertiary)
                    Text(L("favorites.empty.title"))
                        .font(.title2.weight(.semibold))
                    Text(L("tv.favorites.hint"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 640)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 40) {
                        if !favoriteChannels.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(L("tv.home.favorite_channels"))
                                    .font(.title2.weight(.semibold))
                                    .padding(.horizontal, 60)

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 204, maximum: 224), spacing: 26, alignment: .top)],
                                    alignment: .leading,
                                    spacing: 26
                                ) {
                                    ForEach(favoriteChannels) { item in
                                        let sid = item.stream.streamId
                                        CompactChannelCard(
                                            title: item.stream.name,
                                            logoURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                                            epg: epgService.snapshot(for: sid),
                                            isFavorite: true,
                                            cardWidth: 204,
                                            action: {
                                                startLivePlayback(stream: item.stream)
                                            },
                                            onToggleFavorite: {
                                                favoritesStore.toggle(playlistId: playlist.id, streamId: sid, type: "live")
                                            }
                                        )
                                        .onAppear {
                                            epgService.requestIfNeeded(streamId: sid)
                                        }
                                    }
                                }
                                .padding(.horizontal, 60)
                            }
                            .focusSection()
                        }

                        if !favoriteMovies.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(L("tv.home.favorite_movies"))
                                    .font(.title2.weight(.semibold))
                                    .padding(.horizontal, 60)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(alignment: .top, spacing: 28) {
                                        ForEach(favoriteMovies) { item in
                                            PosterCard(
                                                title: item.stream.name,
                                                subtitle: item.categoryName,
                                                imageURL: item.stream.streamIcon.flatMap(URL.init(string:)),
                                                posterWidth: 220,
                                                isFavorite: true,
                                                action: { selectedMovie = item.stream },
                                                onToggleFavorite: {
                                                    favoritesStore.toggle(playlistId: playlist.id, streamId: item.stream.streamId, type: "vod")
                                                }
                                            )
                                        }
                                    }
                                    .padding(.horizontal, 60)
                                    .padding(.vertical, 14)
                                }
                            }
                            .focusSection()
                        }

                        if !favoriteSeries.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                Text(L("tv.home.favorite_series"))
                                    .font(.title2.weight(.semibold))
                                    .padding(.horizontal, 60)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(alignment: .top, spacing: 28) {
                                        ForEach(favoriteSeries) { item in
                                            PosterCard(
                                                title: item.series.name,
                                                subtitle: item.categoryName,
                                                imageURL: item.series.cover.flatMap(URL.init(string:)),
                                                posterWidth: 220,
                                                isFavorite: true,
                                                action: { selectedSeries = item.series },
                                                onToggleFavorite: {
                                                    favoritesStore.toggle(playlistId: playlist.id, streamId: item.series.seriesId, type: "series")
                                                }
                                            )
                                        }
                                    }
                                    .padding(.horizontal, 60)
                                    .padding(.vertical, 14)
                                }
                            }
                            .focusSection()
                        }
                    }
                    .padding(.vertical, 32)
                }
            }
        }
        .navigationTitle(L("favorites.title"))
        .fullScreenCover(item: $playingQueue) { session in
            PlayerView(items: session.items, startIndex: session.startIndex)
        }
        .fullScreenCover(item: $selectedMovie) { movie in
            NavigationStack {
                MovieDetailView(playlist: playlist, movie: movie)
            }
        }
        .fullScreenCover(item: $selectedSeries) { series in
            NavigationStack {
                SeriesDetailView(playlist: playlist, series: series)
            }
        }
    }

    private func startLivePlayback(stream: DBLiveStream) {
        let queue = favoriteChannels.map(\.stream)
        var items: [PlayableItem] = []
        var targetIndex = 0
        for candidate in queue {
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
        playingQueue = PlayableLiveQueue(items: items, startIndex: targetIndex)
    }
}
