import Foundation
import GRDB
import GRDBQuery
import Combine

// MARK: - Shared Live TV Playback Coordinator (supports background playback under Main Menu)

@MainActor
final class TVPlaybackCoordinator: ObservableObject {
    static let shared = TVPlaybackCoordinator()

    @Published private(set) var liveSession: PlayableLiveQueue?
    @Published var isFullScreen: Bool = false
    @Published private(set) var currentStreamId: Int?
    @Published private(set) var currentTitle: String = ""
    @Published private(set) var currentLogoURL: URL?

    func playLive(items: [PlayableItem], startIndex: Int, categoryId: String?) {
        guard !items.isEmpty else { return }
        let idx = max(0, min(startIndex, items.count - 1))
        let targetSid = items[idx].historyTags.flatMap { Int($0.streamId) }

        if liveSession != nil, let targetSid, currentStreamId == targetSid {
            isFullScreen = true
            return
        }

        currentStreamId = targetSid
        currentTitle = items[idx].title
        currentLogoURL = items[idx].historyTags?.imageURL.flatMap(URL.init(string:))
        liveSession = PlayableLiveQueue(items: items, startIndex: idx, categoryId: categoryId)
        isFullScreen = true
    }

    func updateNowPlaying(item: PlayableItem) {
        currentStreamId = item.historyTags.flatMap { Int($0.streamId) }
        currentTitle = item.title
        currentLogoURL = item.historyTags?.imageURL.flatMap(URL.init(string:))
    }

    func minimizeToMenu() {
        guard liveSession != nil else { return }
        isFullScreen = false
    }

    func returnToFullScreen() {
        guard liveSession != nil else { return }
        isFullScreen = true
    }

    func stopLive() {
        liveSession = nil
        isFullScreen = false
        currentStreamId = nil
        currentTitle = ""
        currentLogoURL = nil
    }
}

// MARK: - Lightweight Floating Toast Feedback (tvOS)

@MainActor
final class TVToastCenter: ObservableObject {
    static let shared = TVToastCenter()

    struct Toast: Equatable {
        let icon: String
        let message: String
        let accentPink: Bool
    }

    @Published private(set) var current: Toast?
    private var hideTask: Task<Void, Never>?

    func show(icon: String, message: String, accentPink: Bool = false) {
        hideTask?.cancel()
        current = Toast(icon: icon, message: message, accentPink: accentPink)
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            current = nil
        }
    }
}

// MARK: - Playlist Cleanup & Build 13 One-Time Clean Start

@MainActor
enum TVPlaylistCleanup {
    private static let legacyResetKey = "odin_tv_clean_reset_v13"

    /// Runs once on first launch of Build 13 to clear legacy playlists & cached streams
    /// from earlier test builds so the user starts cleanly on the Add Server screen.
    static func performOneTimeLegacyResetIfNeeded(database: AppDatabase? = nil) async -> Bool {
        let db = database ?? .shared
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: legacyResetKey) else { return false }
        defaults.set(true, forKey: legacyResetKey)
        await deleteAllPlaylists(exceptId: nil, database: db)
        defaults.removeObject(forKey: "lastPlaylistId")
        return true
    }

    static func deletePlaylist(id: UUID, database: AppDatabase? = nil) async {
        let db = database ?? .shared
        if PlaylistContentStore.shared.activePlaylistId == id {
            TVPlaybackCoordinator.shared.stopLive()
            PlaylistContentStore.shared.reset()
        }
        ContinueWatchingExcludedCategoryStore.shared.removeAll(playlistId: id)
        TVEPGMappingStore.shared.removeAll(playlistId: id)
        do {
            _ = try await db.write { db in
                try Playlist.deleteOne(db, id: id)
            }
        } catch {
            print("[TVPlaylistCleanup] deletePlaylist failed: \(error)")
        }
    }

    static func deleteAllPlaylists(exceptId keepId: UUID?, database: AppDatabase? = nil) async {
        let db = database ?? .shared
        let existing: [Playlist] = (try? await db.read { db in
            try Playlist.fetchAll(db)
        }) ?? []
        let targets = existing.filter { $0.id != keepId }
        guard !targets.isEmpty else { return }

        for p in targets {
            ContinueWatchingExcludedCategoryStore.shared.removeAll(playlistId: p.id)
            TVEPGMappingStore.shared.removeAll(playlistId: p.id)
        }
        if let active = PlaylistContentStore.shared.activePlaylistId, active != keepId {
            TVPlaybackCoordinator.shared.stopLive()
            PlaylistContentStore.shared.reset()
        }
        let targetIds = targets.map(\.id)
        do {
            _ = try await db.write { db in
                for tid in targetIds {
                    try Playlist.deleteOne(db, id: tid)
                }
            }
        } catch {
            print("[TVPlaylistCleanup] deleteAllPlaylists failed: \(error)")
        }
    }
}

// MARK: - Favorites Store (tvOS)

@MainActor
final class TVFavoritesStore: ObservableObject {
    static let shared = TVFavoritesStore()

    @Published private(set) var liveIds: Set<Int> = []
    @Published private(set) var vodIds: Set<Int> = []
    @Published private(set) var seriesIds: Set<Int> = []

    private var loadedPlaylistId: UUID?

    func load(playlistId: UUID, force: Bool = false) async {
        if !force, loadedPlaylistId == playlistId { return }
        loadedPlaylistId = playlistId
        do {
            let rows = try await AppDatabase.shared.read { db in
                try DBFavorite
                    .filter(Column("playlistId") == playlistId)
                    .order(Column("createdAt").desc)
                    .fetchAll(db)
            }
            liveIds = Set(rows.filter { $0.type == "live" }.map(\.streamId))
            vodIds = Set(rows.filter { $0.type == "vod" }.map(\.streamId))
            seriesIds = Set(rows.filter { $0.type == "series" }.map(\.streamId))
        } catch {
            print("[TVFavoritesStore] load failed: \(error)")
        }
    }

    func isFavorite(streamId: Int, type: String) -> Bool {
        switch type {
        case "live":   return liveIds.contains(streamId)
        case "vod":    return vodIds.contains(streamId)
        case "series": return seriesIds.contains(streamId)
        default:       return false
        }
    }

    func toggle(playlistId: UUID, streamId: Int, type: String, title: String? = nil) {
        let wasFav = isFavorite(streamId: streamId, type: type)
        switch type {
        case "live":
            if wasFav { liveIds.remove(streamId) } else { liveIds.insert(streamId) }
        case "vod":
            if wasFav { vodIds.remove(streamId) } else { vodIds.insert(streamId) }
        case "series":
            if wasFav { seriesIds.remove(streamId) } else { seriesIds.insert(streamId) }
        default:
            return
        }

        let suffix = wasFav ? L("tv.favorites.removed_toast") : L("tv.favorites.added_toast")
        let toastMessage = (title?.isEmpty == false) ? "\(title!) — \(suffix)" : suffix
        TVToastCenter.shared.show(
            icon: wasFav ? "heart.slash" : "heart.fill",
            message: toastMessage,
            accentPink: !wasFav
        )

        Task {
            do {
                try await AppDatabase.shared.write { db in
                    if wasFav {
                        try db.execute(
                            sql: "DELETE FROM favorite WHERE streamId = ? AND playlistId = ? AND type = ?",
                            arguments: [streamId, playlistId, type]
                        )
                    } else {
                        let fav = DBFavorite(
                            streamId: streamId,
                            playlistId: playlistId,
                            type: type,
                            createdAt: Date()
                        )
                        try fav.save(db)
                    }
                }
            } catch {
                print("[TVFavoritesStore] toggle failed: \(error)")
            }
        }
    }
}

// MARK: - Continue Watching Category Exclusions

/// Playlist + içerik tipi başına "İzlemeye Devam Et" (watch history) dışına alınan kategori
/// ID'lerini UserDefaults'ta saklar.
@MainActor
final class ContinueWatchingExcludedCategoryStore: ObservableObject {
    static let shared = ContinueWatchingExcludedCategoryStore()

    nonisolated static let uncategorizedCategoryId = "__uncategorized__"
    nonisolated static let ungroupedM3ULabel = "Diğer"

    nonisolated struct ExclusionSet: Equatable, Sendable {
        let live: Set<String>
        let vod: Set<String>
        let series: Set<String>
        let m3u: Set<String>

        static let empty = ExclusionSet(live: [], vod: [], series: [], m3u: [])

        var isEmpty: Bool {
            live.isEmpty && vod.isEmpty && series.isEmpty && m3u.isEmpty
        }
    }

    @Published private(set) var version: Int = 0
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private static func storageKey(playlistId: UUID, type: String) -> String {
        "continue_watching_excluded_categories.\(playlistId.uuidString).\(type)"
    }

    func excludedIds(playlistId: UUID, type: String) -> Set<String> {
        let arr = defaults.stringArray(forKey: Self.storageKey(playlistId: playlistId, type: type)) ?? []
        return Set(arr)
    }

    func exclusionSet(playlistId: UUID) -> ExclusionSet {
        ExclusionSet(
            live: excludedIds(playlistId: playlistId, type: "live"),
            vod: excludedIds(playlistId: playlistId, type: "vod"),
            series: excludedIds(playlistId: playlistId, type: "series"),
            m3u: excludedIds(playlistId: playlistId, type: "m3u")
        )
    }

    func isExcluded(playlistId: UUID, type: String, categoryId: String) -> Bool {
        excludedIds(playlistId: playlistId, type: type).contains(categoryId)
    }

    func setExcluded(_ exclude: Bool, playlistId: UUID, type: String, categoryId: String) {
        var current = excludedIds(playlistId: playlistId, type: type)
        let changed: Bool
        if exclude {
            changed = current.insert(categoryId).inserted
        } else {
            changed = current.remove(categoryId) != nil
        }
        guard changed else { return }
        defaults.set(Array(current), forKey: Self.storageKey(playlistId: playlistId, type: type))
        version &+= 1
    }

    func totalExcludedCount(playlistId: UUID, types: [String]) -> Int {
        types.reduce(0) { $0 + excludedIds(playlistId: playlistId, type: $1).count }
    }

    func removeAll(playlistId: UUID) {
        var changed = false
        for type in ["live", "vod", "series", "m3u"] {
            let key = Self.storageKey(playlistId: playlistId, type: type)
            if defaults.object(forKey: key) != nil {
                defaults.removeObject(forKey: key)
                changed = true
            }
        }
        if changed { version &+= 1 }
    }
}

nonisolated enum ContinueWatchingExclusionResolver {
    private static func normalizedXtream(_ raw: String?) -> String {
        guard let raw else { return ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId : trimmed
    }

    private static func normalizedM3U(_ raw: String?) -> String {
        guard let raw else { return ContinueWatchingExcludedCategoryStore.ungroupedM3ULabel }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ContinueWatchingExcludedCategoryStore.ungroupedM3ULabel : trimmed
    }

    static func isExcluded(
        playlistId: UUID,
        type: String,
        streamId: String,
        seriesId: String?,
        exclusions: ContinueWatchingExcludedCategoryStore.ExclusionSet,
        db: Database
    ) throws -> Bool {
        guard !exclusions.isEmpty else { return false }

        switch type {
        case "live":
            if !exclusions.live.isEmpty, let sid = Int(streamId) {
                let row = try Row.fetchOne(
                    db,
                    sql: """
                    SELECT COALESCE(c.id, ?) AS resolvedCategoryId
                    FROM liveStream s
                    LEFT JOIN category c
                      ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'live'
                    WHERE s.playlistId = ? AND s.streamId = ?
                    LIMIT 1
                    """,
                    arguments: [ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId, playlistId, sid]
                )
                if let row, exclusions.live.contains(normalizedXtream(row["resolvedCategoryId"])) {
                    return true
                }
            }
            if !exclusions.m3u.isEmpty {
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT groupTitle FROM m3uChannel WHERE playlistId = ? AND id = ? LIMIT 1",
                    arguments: [playlistId, streamId]
                )
                if let row, exclusions.m3u.contains(normalizedM3U(row["groupTitle"])) {
                    return true
                }
            }
            return false

        case "vod":
            if !exclusions.vod.isEmpty, let sid = Int(streamId) {
                let row = try Row.fetchOne(
                    db,
                    sql: """
                    SELECT COALESCE(c.id, ?) AS resolvedCategoryId
                    FROM vodStream s
                    LEFT JOIN category c
                      ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'vod'
                    WHERE s.playlistId = ? AND s.streamId = ?
                    LIMIT 1
                    """,
                    arguments: [ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId, playlistId, sid]
                )
                if let row, exclusions.vod.contains(normalizedXtream(row["resolvedCategoryId"])) {
                    return true
                }
            }
            if !exclusions.m3u.isEmpty {
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT groupTitle FROM m3uChannel WHERE playlistId = ? AND id = ? LIMIT 1",
                    arguments: [playlistId, streamId]
                )
                if let row, exclusions.m3u.contains(normalizedM3U(row["groupTitle"])) {
                    return true
                }
            }
            return false

        case "series":
            if !exclusions.series.isEmpty {
                let key = (seriesId?.isEmpty == false) ? seriesId! : streamId
                if let sid = Int(key) {
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                        SELECT COALESCE(c.id, ?) AS resolvedCategoryId
                        FROM series s
                        LEFT JOIN category c
                          ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'series'
                        WHERE s.playlistId = ? AND s.seriesId = ?
                        LIMIT 1
                        """,
                        arguments: [ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId, playlistId, sid]
                    )
                    if let row, exclusions.series.contains(normalizedXtream(row["resolvedCategoryId"])) {
                        return true
                    }
                }
            }
            return false

        default:
            return false
        }
    }

    static func filter(
        _ rows: [DBWatchHistory],
        playlistId: UUID,
        exclusions: ContinueWatchingExcludedCategoryStore.ExclusionSet,
        db: Database
    ) throws -> [DBWatchHistory] {
        guard !exclusions.isEmpty, !rows.isEmpty else { return rows }

        var liveCategories: [Int: String] = [:]
        if !exclusions.live.isEmpty {
            let ids = Set(rows.filter { $0.type == "live" }.compactMap { Int($0.streamId) })
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [
                    ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId,
                    playlistId,
                ]
                args.append(contentsOf: ids.map { $0 as any DatabaseValueConvertible })
                let fetched = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT s.streamId, COALESCE(c.id, ?) AS resolvedCategoryId
                    FROM liveStream s
                    LEFT JOIN category c
                      ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'live'
                    WHERE s.playlistId = ? AND s.streamId IN (\(placeholders))
                    """,
                    arguments: StatementArguments(args)
                )
                for r in fetched {
                    if let sid: Int = r["streamId"] {
                        liveCategories[sid] = normalizedXtream(r["resolvedCategoryId"])
                    }
                }
            }
        }

        var vodCategories: [Int: String] = [:]
        if !exclusions.vod.isEmpty {
            let ids = Set(rows.filter { $0.type == "vod" }.compactMap { Int($0.streamId) })
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [
                    ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId,
                    playlistId,
                ]
                args.append(contentsOf: ids.map { $0 as any DatabaseValueConvertible })
                let fetched = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT s.streamId, COALESCE(c.id, ?) AS resolvedCategoryId
                    FROM vodStream s
                    LEFT JOIN category c
                      ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'vod'
                    WHERE s.playlistId = ? AND s.streamId IN (\(placeholders))
                    """,
                    arguments: StatementArguments(args)
                )
                for r in fetched {
                    if let sid: Int = r["streamId"] {
                        vodCategories[sid] = normalizedXtream(r["resolvedCategoryId"])
                    }
                }
            }
        }

        var seriesCategories: [Int: String] = [:]
        if !exclusions.series.isEmpty {
            let ids = Set(rows.filter { $0.type == "series" }.compactMap { row -> Int? in
                let key = (row.seriesId?.isEmpty == false) ? row.seriesId! : row.streamId
                return Int(key)
            })
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [
                    ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId,
                    playlistId,
                ]
                args.append(contentsOf: ids.map { $0 as any DatabaseValueConvertible })
                let fetched = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT s.seriesId, COALESCE(c.id, ?) AS resolvedCategoryId
                    FROM series s
                    LEFT JOIN category c
                      ON c.id = s.categoryId AND c.playlistId = s.playlistId AND c.type = 'series'
                    WHERE s.playlistId = ? AND s.seriesId IN (\(placeholders))
                    """,
                    arguments: StatementArguments(args)
                )
                for r in fetched {
                    if let sid: Int = r["seriesId"] {
                        seriesCategories[sid] = normalizedXtream(r["resolvedCategoryId"])
                    }
                }
            }
        }

        var m3uGroups: [String: String] = [:]
        if !exclusions.m3u.isEmpty {
            let ids = Set(rows.filter { $0.type == "live" || $0.type == "vod" }.map(\.streamId))
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [playlistId]
                args.append(contentsOf: ids.map { $0 as any DatabaseValueConvertible })
                let fetched = try Row.fetchAll(
                    db,
                    sql: "SELECT id, groupTitle FROM m3uChannel WHERE playlistId = ? AND id IN (\(placeholders))",
                    arguments: StatementArguments(args)
                )
                for r in fetched {
                    if let cid: String = r["id"] {
                        m3uGroups[cid] = normalizedM3U(r["groupTitle"])
                    }
                }
            }
        }

        return rows.filter { row in
            switch row.type {
            case "live":
                if let sid = Int(row.streamId), let cat = liveCategories[sid], exclusions.live.contains(cat) {
                    return false
                }
                if let group = m3uGroups[row.streamId], exclusions.m3u.contains(group) {
                    return false
                }
                return true
            case "vod":
                if let sid = Int(row.streamId), let cat = vodCategories[sid], exclusions.vod.contains(cat) {
                    return false
                }
                if let group = m3uGroups[row.streamId], exclusions.m3u.contains(group) {
                    return false
                }
                return true
            case "series":
                let key = (row.seriesId?.isEmpty == false) ? row.seriesId! : row.streamId
                if let sid = Int(key), let cat = seriesCategories[sid], exclusions.series.contains(cat) {
                    return false
                }
                return true
            default:
                return true
            }
        }
    }
}

struct PlaylistRequest: Queryable, Equatable {
    static var defaultValue: [Playlist]? { nil }

    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[Playlist]?, Never> {
        ValueObservation
            .tracking { db in try Playlist.fetchAll(db) }
            .publisher(in: appDatabase.reader)
            .map { $0 as [Playlist]? }
            .catch { _ in Just([] as [Playlist]?) }
            .eraseToAnyPublisher()
    }
}

/// Most-recently-watched items for a playlist, optionally filtered by type
/// ("live" / "vod" / "series"). Used by the "Continue Watching" shelf at
/// the top of each dashboard tab.
struct RecentWatchHistoryRequest: Queryable, Equatable {
    static var defaultValue: [DBWatchHistory] { [] }

    let playlistId: UUID
    var limit: Int = 20
    var type: String? = nil
    var excludedCategories: ContinueWatchingExcludedCategoryStore.ExclusionSet = .empty

    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[DBWatchHistory], Never> {
        ValueObservation
            .tracking { db in
                var request = DBWatchHistory.filter(Column("playlistId") == playlistId)
                if let type = type {
                    request = request.filter(Column("type") == type)
                }
                if excludedCategories.isEmpty {
                    return try request
                        .order(Column("lastWatchedAt").desc)
                        .limit(limit)
                        .fetchAll(db)
                }
                let candidates = try request
                    .order(Column("lastWatchedAt").desc)
                    .limit(max(limit * 5, 300))
                    .fetchAll(db)
                let filtered = try ContinueWatchingExclusionResolver.filter(
                    candidates,
                    playlistId: playlistId,
                    exclusions: excludedCategories,
                    db: db
                )
                return Array(filtered.prefix(limit))
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

/// One entry in the series-focused Continue Watching shelf: the series
/// identity plus the most recent episode's progress, so the shelf can show
/// the series poster while still rendering a progress bar.
struct RecentSeriesHistoryEntry: Identifiable, Equatable {
    let series: DBSeries
    let lastWatchedAt: Date
    let recentStreamId: String
    let lastTimeMs: Int
    let durationMs: Int
    var id: String { series.id }
}

/// Deduplicates series watch history by `seriesId`, keeping only the most
/// recent row per series, and joins the matching `DBSeries` for cover/title.
struct RecentSeriesHistoryRequest: Queryable, Equatable {
    static var defaultValue: [RecentSeriesHistoryEntry] { [] }

    let playlistId: UUID
    var limit: Int = 15
    var excludedCategories: ContinueWatchingExcludedCategoryStore.ExclusionSet = .empty

    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[RecentSeriesHistoryEntry], Never> {
        ValueObservation
            .tracking { db -> [RecentSeriesHistoryEntry] in
                var histories = try DBWatchHistory
                    .filter(Column("playlistId") == playlistId && Column("type") == "series")
                    .order(Column("lastWatchedAt").desc)
                    .fetchAll(db)

                if !excludedCategories.series.isEmpty {
                    histories = try ContinueWatchingExclusionResolver.filter(
                        histories,
                        playlistId: playlistId,
                        exclusions: excludedCategories,
                        db: db
                    )
                }

                var seenSeriesIds = Set<String>()
                var uniqueHistories: [DBWatchHistory] = []
                for h in histories {
                    guard let sid = h.seriesId, !seenSeriesIds.contains(sid) else { continue }
                    seenSeriesIds.insert(sid)
                    uniqueHistories.append(h)
                    if uniqueHistories.count >= limit { break }
                }

                let seriesIdInts = uniqueHistories.compactMap { $0.seriesId.flatMap(Int.init) }
                guard !seriesIdInts.isEmpty else { return [] }

                let seriesRows = try DBSeries
                    .filter(Column("playlistId") == playlistId
                            && seriesIdInts.contains(Column("seriesId")))
                    .fetchAll(db)
                let seriesMap = Dictionary(
                    uniqueKeysWithValues: seriesRows.map { (String($0.seriesId), $0) }
                )

                return uniqueHistories.compactMap { h in
                    guard let sid = h.seriesId, let s = seriesMap[sid] else { return nil }
                    return RecentSeriesHistoryEntry(
                        series: s,
                        lastWatchedAt: h.lastWatchedAt,
                        recentStreamId: h.streamId,
                        lastTimeMs: h.lastTimeMs,
                        durationMs: h.durationMs
                    )
                }
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}
