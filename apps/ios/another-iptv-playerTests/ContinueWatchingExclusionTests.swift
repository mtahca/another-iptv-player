import Foundation
import GRDB
import Testing
@testable import another_iptv_player

@MainActor
@Suite("Continue watching category exclusions")
struct ContinueWatchingExclusionTests {
    private let playlist = PlaylistCatalogFixture.playlist()

    private func seededDatabase() async throws -> AppDatabase {
        let database = try await PlaylistCatalogFixture.database(with: playlist)
        let categories = [
            PlaylistCatalogFixture.category("1", type: "live", sortIndex: 0, in: playlist),
            PlaylistCatalogFixture.category("2", type: "live", sortIndex: 1, in: playlist),
            PlaylistCatalogFixture.category("10", type: "vod", in: playlist),
            PlaylistCatalogFixture.category("11", type: "vod", in: playlist),
            PlaylistCatalogFixture.category("20", type: "series", in: playlist),
            PlaylistCatalogFixture.category("21", type: "series", in: playlist),
        ]
        let live = [
            PlaylistCatalogFixture.live(1, category: "1", in: playlist),
            PlaylistCatalogFixture.live(2, category: "2", in: playlist),
            PlaylistCatalogFixture.live(3, category: nil, in: playlist),
        ]
        let movies = [
            PlaylistCatalogFixture.vod(100, category: "10", in: playlist),
            PlaylistCatalogFixture.vod(101, category: "11", in: playlist),
        ]
        let series = [
            PlaylistCatalogFixture.series(200, category: "20", in: playlist),
            PlaylistCatalogFixture.series(201, category: "21", in: playlist),
        ]
        try await database.write { db in
            for c in categories { try c.save(db) }
            for s in live { try s.save(db) }
            for m in movies { try m.save(db) }
            for s in series { try s.save(db) }
        }
        return database
    }

    @Test func excludesLiveMoviesSeriesAndUncategorizedCategories() async throws {
        let database = try await seededDatabase()
        let exclusions = ContinueWatchingExcludedCategoryStore.ExclusionSet(
            live: ["1", PlaylistContentStore.uncategorizedCategoryId],
            vod: ["10"],
            series: ["20"],
            m3u: []
        )

        let now = Date()
        let historyRows = [
            DBWatchHistory(
                id: "\(playlist.id)_live_1", playlistId: playlist.id, streamId: "1",
                type: "live", lastTimeMs: 0, durationMs: 0, lastWatchedAt: now,
                seriesId: nil, title: "Excluded Live", secondaryTitle: nil,
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_live_2", playlistId: playlist.id, streamId: "2",
                type: "live", lastTimeMs: 0, durationMs: 0, lastWatchedAt: now,
                seriesId: nil, title: "Allowed Live", secondaryTitle: nil,
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_live_3", playlistId: playlist.id, streamId: "3",
                type: "live", lastTimeMs: 0, durationMs: 0, lastWatchedAt: now,
                seriesId: nil, title: "Uncategorized Live", secondaryTitle: nil,
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_vod_100", playlistId: playlist.id, streamId: "100",
                type: "vod", lastTimeMs: 10_000, durationMs: 100_000, lastWatchedAt: now,
                seriesId: nil, title: "Excluded Movie", secondaryTitle: nil,
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_vod_101", playlistId: playlist.id, streamId: "101",
                type: "vod", lastTimeMs: 10_000, durationMs: 100_000, lastWatchedAt: now,
                seriesId: nil, title: "Allowed Movie", secondaryTitle: nil,
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_series_ep1", playlistId: playlist.id, streamId: "ep1",
                type: "series", lastTimeMs: 10_000, durationMs: 100_000, lastWatchedAt: now,
                seriesId: "200", title: "Excluded Episode", secondaryTitle: "Series 200",
                imageURL: nil, containerExtension: nil
            ),
            DBWatchHistory(
                id: "\(playlist.id)_series_ep2", playlistId: playlist.id, streamId: "ep2",
                type: "series", lastTimeMs: 10_000, durationMs: 100_000, lastWatchedAt: now,
                seriesId: "201", title: "Allowed Episode", secondaryTitle: "Series 201",
                imageURL: nil, containerExtension: nil
            ),
        ]

        let pid = playlist.id
        let (filtered, excludedChecks) = try await database.read { db in
            let kept = try ContinueWatchingExclusionResolver.filter(
                historyRows,
                playlistId: pid,
                exclusions: exclusions,
                db: db
            )
            let checks = (
                liveExcluded: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "live", streamId: "1", seriesId: nil,
                    exclusions: exclusions, db: db
                ),
                liveAllowed: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "live", streamId: "2", seriesId: nil,
                    exclusions: exclusions, db: db
                ),
                liveUncat: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "live", streamId: "3", seriesId: nil,
                    exclusions: exclusions, db: db
                ),
                vodExcluded: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "vod", streamId: "100", seriesId: nil,
                    exclusions: exclusions, db: db
                ),
                seriesExcluded: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "series", streamId: "ep1", seriesId: "200",
                    exclusions: exclusions, db: db
                ),
                seriesAllowed: try ContinueWatchingExclusionResolver.isExcluded(
                    playlistId: pid, type: "series", streamId: "ep2", seriesId: "201",
                    exclusions: exclusions, db: db
                )
            )
            return (kept, checks)
        }

        #expect(excludedChecks.liveExcluded == true)
        #expect(excludedChecks.liveAllowed == false)
        #expect(excludedChecks.liveUncat == true)
        #expect(excludedChecks.vodExcluded == true)
        #expect(excludedChecks.seriesExcluded == true)
        #expect(excludedChecks.seriesAllowed == false)

        let keptIds = Set(filtered.map(\.id))
        #expect(keptIds == Set([
            "\(playlist.id)_live_2",
            "\(playlist.id)_vod_101",
            "\(playlist.id)_series_ep2",
        ]))
    }

    @Test func storePersistsAndRemovesPerPlaylistExclusions() {
        let suiteName = "ContinueWatchingExclusionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ContinueWatchingExcludedCategoryStore(defaults: defaults)
        let pid = UUID()

        #expect(!store.isExcluded(playlistId: pid, type: "live", categoryId: "42"))
        store.setExcluded(true, playlistId: pid, type: "live", categoryId: "42")
        store.setExcluded(true, playlistId: pid, type: "vod", categoryId: "99")
        store.setExcluded(true, playlistId: pid, type: "series", categoryId: "7")

        #expect(store.isExcluded(playlistId: pid, type: "live", categoryId: "42"))
        #expect(store.totalExcludedCount(playlistId: pid, types: ["live", "vod", "series"]) == 3)

        store.toggle(playlistId: pid, type: "vod", categoryId: "99")
        #expect(!store.isExcluded(playlistId: pid, type: "vod", categoryId: "99"))
        #expect(store.totalExcludedCount(playlistId: pid, types: ["live", "vod", "series"]) == 2)

        store.removeAll(playlistId: pid)
        #expect(store.totalExcludedCount(playlistId: pid, types: ["live", "vod", "series"]) == 0)
    }
}
