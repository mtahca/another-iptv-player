import SwiftUI

struct SeriesTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @State private var selectedSeries: DBSeries?
    @State private var navigatedCategory: DBCategory?

    var body: some View {
        CategoryListView(
            categories: contentStore.seriesCategories,
            itemsForCategory: { contentStore.seriesItemsByCategoryId[$0.id] ?? [] },
            cardWidth: 230,
            emptyTitle: L("series.empty"),
            emptyIcon: "play.tv",
            shelfEmptyMessage: L("series.empty"),
            isLoading: !contentStore.streamsLoaded,
            onCategoryTap: { navigatedCategory = $0 },
            header: {
                ContinueWatchingSeriesShelf(playlist: playlist) { entry in
                    selectedSeries = entry.series
                }
            }
        ) { (item: SeriesWithCategory) in
            PosterCard(
                title: item.series.name,
                subtitle: nil,
                imageURL: item.series.cover.flatMap(URL.init(string:)),
                posterWidth: 230,
                isFavorite: favoritesStore.isFavorite(streamId: item.series.seriesId, type: "series"),
                action: { selectedSeries = item.series },
                onToggleFavorite: {
                    favoritesStore.toggle(playlistId: playlist.id, streamId: item.series.seriesId, type: "series")
                }
            )
        }
        .navigationTitle(L("dashboard.series"))
        .navigationDestination(item: $navigatedCategory) { category in
            CategoryGridView(
                title: category.name,
                items: contentStore.seriesItemsByCategoryId[category.id] ?? [],
                cardWidth: 230,
                emptyIcon: "play.tv",
                emptyMessage: L("series.empty")
            ) { (item: SeriesWithCategory) in
                PosterCard(
                    title: item.series.name,
                    subtitle: nil,
                    imageURL: item.series.cover.flatMap(URL.init(string:)),
                    posterWidth: 230,
                    isFavorite: favoritesStore.isFavorite(streamId: item.series.seriesId, type: "series"),
                    action: { selectedSeries = item.series },
                    onToggleFavorite: {
                        favoritesStore.toggle(playlistId: playlist.id, streamId: item.series.seriesId, type: "series")
                    }
                )
            }
        }
        .fullScreenCover(item: $selectedSeries) { series in
            NavigationStack {
                SeriesDetailView(playlist: playlist, series: series)
            }
        }
    }
}
