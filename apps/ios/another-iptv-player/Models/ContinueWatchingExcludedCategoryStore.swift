import Combine
import Foundation
import GRDB

/// Playlist + içerik tipi başına "İzlemeye Devam Et" (watch history) dışına alınan kategori
/// ID'lerini UserDefaults'ta saklar. Yazımda `@Published` versiyon artar; `@ObservedObject`
/// kullanan view'lar otomatik yenilenir.
@MainActor
final class ContinueWatchingExcludedCategoryStore: ObservableObject {
    static let shared = ContinueWatchingExcludedCategoryStore()

    nonisolated struct ExclusionSet: Equatable, Sendable {
        let live: Set<String>
        let vod: Set<String>
        let series: Set<String>
        let m3u: Set<String>

        static let empty = ExclusionSet(live: [], vod: [], series: [], m3u: [])

        var isEmpty: Bool {
            live.isEmpty && vod.isEmpty && series.isEmpty && m3u.isEmpty
        }

        func ids(for type: String) -> Set<String> {
            switch type {
            case "live": return live
            case "vod": return vod
            case "series": return series
            case "m3u": return m3u
            default: return []
            }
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

    func toggle(playlistId: UUID, type: String, categoryId: String) {
        let currentlyExcluded = isExcluded(playlistId: playlistId, type: type, categoryId: categoryId)
        setExcluded(!currentlyExcluded, playlistId: playlistId, type: type, categoryId: categoryId)
    }

    func totalExcludedCount(playlistId: UUID, types: [String]) -> Int {
        types.reduce(0) { $0 + excludedIds(playlistId: playlistId, type: $1).count }
    }

    /// Playlist silindiğinde çağrılır — bu playlist'e ait tüm hariç tutma kayıtlarını siler.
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

/// Veritabanı satırlarını kategori bazlı "İzlemeye Devam Et" hariç tutma listesine göre
/// denetler ve filtreler. Hem kayıt anında (`WatchHistoryTags.save`) hem de sorgu anında
/// (`RecentWatchHistoryRequest`) tek gerçek kaynak olarak kullanılır.
nonisolated enum ContinueWatchingExclusionResolver {
    private static func normalizedXtreamCategoryId(_ raw: String?) -> String {
        guard let raw else { return PlaylistContentStore.uncategorizedCategoryId }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? PlaylistContentStore.uncategorizedCategoryId : trimmed
    }

    private static func normalizedM3UGroup(_ raw: String?) -> String {
        guard let raw else { return M3UContentStore.ungroupedLabel }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? M3UContentStore.ungroupedLabel : trimmed
    }

    /// Tek bir içerik kaydı için kategori hariç tutulmuş mu?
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
                    arguments: [PlaylistContentStore.uncategorizedCategoryId, playlistId, sid]
                )
                if let row {
                    let catId = normalizedXtreamCategoryId(row["resolvedCategoryId"])
                    if exclusions.live.contains(catId) { return true }
                }
            }
            if !exclusions.m3u.isEmpty {
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT groupTitle FROM m3uChannel WHERE playlistId = ? AND id = ? LIMIT 1",
                    arguments: [playlistId, streamId]
                )
                if let row {
                    let group = normalizedM3UGroup(row["groupTitle"])
                    if exclusions.m3u.contains(group) { return true }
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
                    arguments: [PlaylistContentStore.uncategorizedCategoryId, playlistId, sid]
                )
                if let row {
                    let catId = normalizedXtreamCategoryId(row["resolvedCategoryId"])
                    if exclusions.vod.contains(catId) { return true }
                }
            }
            if !exclusions.m3u.isEmpty {
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT groupTitle FROM m3uChannel WHERE playlistId = ? AND id = ? LIMIT 1",
                    arguments: [playlistId, streamId]
                )
                if let row {
                    let group = normalizedM3UGroup(row["groupTitle"])
                    if exclusions.m3u.contains(group) { return true }
                }
            }
            return false

        case "series":
            if !exclusions.series.isEmpty {
                let key = seriesId?.isEmpty == false ? seriesId! : streamId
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
                        arguments: [PlaylistContentStore.uncategorizedCategoryId, playlistId, sid]
                    )
                    if let row {
                        let catId = normalizedXtreamCategoryId(row["resolvedCategoryId"])
                        if exclusions.series.contains(catId) { return true }
                    }
                }
            }
            return false

        default:
            return false
        }
    }

    /// Birden fazla `DBWatchHistory` satırını toplu sorguyla filtreler.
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
                var args: [DatabaseValueConvertible] = [PlaylistContentStore.uncategorizedCategoryId, playlistId]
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
                        liveCategories[sid] = normalizedXtreamCategoryId(r["resolvedCategoryId"])
                    }
                }
            }
        }

        var vodCategories: [Int: String] = [:]
        if !exclusions.vod.isEmpty {
            let ids = Set(rows.filter { $0.type == "vod" }.compactMap { Int($0.streamId) })
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [DatabaseValueConvertible] = [PlaylistContentStore.uncategorizedCategoryId, playlistId]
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
                        vodCategories[sid] = normalizedXtreamCategoryId(r["resolvedCategoryId"])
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
                var args: [DatabaseValueConvertible] = [PlaylistContentStore.uncategorizedCategoryId, playlistId]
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
                        seriesCategories[sid] = normalizedXtreamCategoryId(r["resolvedCategoryId"])
                    }
                }
            }
        }

        var m3uGroups: [String: String] = [:]
        if !exclusions.m3u.isEmpty {
            let ids = Set(rows.filter { $0.type == "live" || $0.type == "vod" }.map(\.streamId))
            if !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                var args: [DatabaseValueConvertible] = [playlistId]
                args.append(contentsOf: ids.map { $0 as any DatabaseValueConvertible })
                let fetched = try Row.fetchAll(
                    db,
                    sql: "SELECT id, groupTitle FROM m3uChannel WHERE playlistId = ? AND id IN (\(placeholders))",
                    arguments: StatementArguments(args)
                )
                for r in fetched {
                    if let cid: String = r["id"] {
                        m3uGroups[cid] = normalizedM3UGroup(r["groupTitle"])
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
