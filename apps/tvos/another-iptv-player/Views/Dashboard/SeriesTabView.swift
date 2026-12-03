import SwiftUI

struct SeriesTabView: View {
    let playlist: Playlist
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var favoritesStore = TVFavoritesStore.shared
    @State private var selectedSeries: DBSeries?
    @State private var navigatedCategory: DBCategory?
    @State private var gridSelectedSeries: DBSeries?

    var body: some View {
        CategoryListView(
            categories: contentStore.seriesCategories,
            itemsForCategory: { contentStore.seriesItemsByCategoryId[$0.id] ?? [] },
            cardWidth: 215,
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
                posterWidth: 215,
                isFavorite: favoritesStore.isFavorite(streamId: item.series.seriesId, type: "series"),
                action: { selectedSeries = item.series },
                onToggleFavorite: {
                    favoritesStore.toggle(
                        playlistId: playlist.id,
                        streamId: item.series.seriesId,
                        type: "series",
                        title: item.series.name
                    )
                }
            )
        }
        .fullScreenCover(item: $navigatedCategory) { category in
            CategoryGridView(
                title: category.name,
                items: contentStore.seriesItemsByCategoryId[category.id] ?? [],
                cardWidth: 215,
                emptyIcon: "play.tv",
                emptyMessage: L("series.empty"),
                onClose: { navigatedCategory = nil }
            ) { (item: SeriesWithCategory) in
                PosterCard(
                    title: item.series.name,
                    subtitle: nil,
                    imageURL: item.series.cover.flatMap(URL.init(string:)),
                    posterWidth: 215,
                    isFavorite: favoritesStore.isFavorite(streamId: item.series.seriesId, type: "series"),
                    action: { gridSelectedSeries = item.series },
                    onToggleFavorite: {
                        favoritesStore.toggle(
                            playlistId: playlist.id,
                            streamId: item.series.seriesId,
                            type: "series",
                            title: item.series.name
                        )
                    }
                )
            }
            .fullScreenCover(item: $gridSelectedSeries) { series in
                NavigationStack {
                    SeriesDetailView(playlist: playlist, series: series)
                }
            }
        }
        .fullScreenCover(item: $selectedSeries) { series in
            NavigationStack {
                SeriesDetailView(playlist: playlist, series: series)
            }
        }
    }
}
