import GRDB
import SwiftUI

/// Ayarlar altında "İzlemeye Devam Et" listesine hiç eklenmeyecek kategorileri seçme ekranı.
/// Xtream listelerinde Canlı TV, Filmler ve Diziler sekmeleri ayrı ayrı yönetilir; M3U
/// listelerinde gruplar listelenir.
struct ContinueWatchingExclusionsView: View {
    let playlist: Playlist

    private struct CategoryRow: Identifiable, Equatable {
        let id: String
        let name: String
        let count: Int
    }

    @ObservedObject private var store = ContinueWatchingExcludedCategoryStore.shared
    @ObservedObject private var locale = LocalizationManager.shared
    @Environment(\.appDatabase) private var appDatabase

    @State private var selectedTab: String = "live"
    @State private var query: String = ""
    @State private var isLoading: Bool = true
    @State private var categoriesByType: [String: [CategoryRow]] = [:]

    private var isM3U: Bool {
        playlist.type == PlaylistKind.m3u.rawValue
    }

    private var activeType: String {
        isM3U ? "m3u" : selectedTab
    }

    private var activeCategories: [CategoryRow] {
        let all = categoriesByType[activeType] ?? []
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return all }
        let search = CatalogTextSearch.Query(trimmed)
        return all.filter { search.matches($0.name) }
    }

    private var excludedSet: Set<String> {
        store.excludedIds(playlistId: playlist.id, type: activeType)
    }

    var body: some View {
        let rows = activeCategories
        let excluded = excludedSet
        let excludedRows = rows.filter { excluded.contains($0.id) }
        let includedRows = rows.filter { !excluded.contains($0.id) }

        List {
            if !isM3U {
                Section {
                    Picker("", selection: $selectedTab) {
                        Text(L("dashboard.live")).tag("live")
                        Text(L("dashboard.movies")).tag("vod")
                        Text(L("dashboard.series")).tag("series")
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                } footer: {
                    Text(L("settings.continue_watching_exclusions.desc"))
                }
            } else {
                Section {
                    EmptyView()
                } footer: {
                    Text(L("settings.continue_watching_exclusions.desc"))
                }
            }

            if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            } else if rows.isEmpty {
                Section {
                    Text(L("category_picker.not_found.message"))
                        .foregroundStyle(.secondary)
                }
            } else {
                if !excludedRows.isEmpty {
                    Section(L("settings.continue_watching_exclusions.excluded_section")) {
                        ForEach(excludedRows) { item in
                            categoryToggleRow(item, isExcluded: true)
                        }
                    }
                }

                if !includedRows.isEmpty {
                    Section(L("settings.continue_watching_exclusions.all_section")) {
                        ForEach(includedRows) { item in
                            categoryToggleRow(item, isExcluded: false)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .animation(.default, value: store.version)
        .navigationTitle(L("settings.continue_watching_exclusions.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: L("category_picker.search_placeholder")
        )
        .task {
            await loadCategories()
        }
    }

    private func categoryToggleRow(_ item: CategoryRow, isExcluded: Bool) -> some View {
        Toggle(
            isOn: Binding(
                get: { isExcluded },
                set: { newValue in
                    store.setExcluded(
                        newValue,
                        playlistId: playlist.id,
                        type: activeType,
                        categoryId: item.id
                    )
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(2)
                Text("\(item.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadCategories() async {
        let pid = playlist.id
        let m3uMode = isM3U
        let db = appDatabase
        let loaded: [String: [CategoryRow]] = (try? await db.read { db in
            if m3uMode {
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT
                        CASE WHEN groupTitle IS NULL OR TRIM(groupTitle) = '' THEN ? ELSE TRIM(groupTitle) END AS grp,
                        COUNT(*) AS cnt,
                        MIN(sortIndex) AS firstSort
                    FROM m3uChannel
                    WHERE playlistId = ?
                    GROUP BY grp
                    ORDER BY firstSort ASC, grp COLLATE NOCASE ASC
                    """,
                    arguments: [M3UContentStore.ungroupedLabel, pid]
                )
                let items = rows.compactMap { row -> CategoryRow? in
                    guard let grp: String = row["grp"] else { return nil }
                    let cnt: Int = row["cnt"] ?? 0
                    return CategoryRow(
                        id: grp,
                        name: M3UContentStore.displayName(forGroup: grp),
                        count: cnt
                    )
                }
                return ["m3u": items]
            }

            func loadXtream(type: String, table: String) throws -> [CategoryRow] {
                let cats = try DBCategory
                    .filter(Column("playlistId") == pid && Column("type") == type)
                    .order(Column("sortIndex"))
                    .fetchAll(db)

                let countRows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT
                        CASE WHEN categoryId IS NULL OR TRIM(categoryId) = '' THEN ? ELSE TRIM(categoryId) END AS cid,
                        COUNT(*) AS cnt
                    FROM \(table)
                    WHERE playlistId = ?
                    GROUP BY cid
                    """,
                    arguments: [PlaylistContentStore.uncategorizedCategoryId, pid]
                )
                var counts: [String: Int] = [:]
                for row in countRows {
                    if let cid: String = row["cid"] {
                        counts[cid] = row["cnt"] ?? 0
                    }
                }

                var result = cats.compactMap { cat -> CategoryRow? in
                    let count = counts[cat.id] ?? 0
                    guard count > 0 else { return nil }
                    return CategoryRow(id: cat.id, name: cat.name, count: count)
                }

                let knownIds = Set(cats.map(\.id))
                let uncategorizedCount = counts.reduce(0) { sum, pair in
                    knownIds.contains(pair.key) ? sum : sum + pair.value
                }
                if uncategorizedCount > 0 {
                    result.append(
                        CategoryRow(
                            id: PlaylistContentStore.uncategorizedCategoryId,
                            name: L("misc.uncategorized"),
                            count: uncategorizedCount
                        )
                    )
                }
                return result
            }

            return [
                "live": try loadXtream(type: "live", table: "liveStream"),
                "vod": try loadXtream(type: "vod", table: "vodStream"),
                "series": try loadXtream(type: "series", table: "series"),
            ]
        }) ?? [:]

        categoriesByType = loaded
        isLoading = false
    }
}
