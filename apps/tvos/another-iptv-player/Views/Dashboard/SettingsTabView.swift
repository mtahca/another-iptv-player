import SwiftUI
import GRDB

struct SettingsTabView: View {
    let playlist: Playlist
    let onSwitchPlaylist: () -> Void
    @EnvironmentObject private var contentStore: PlaylistContentStore
    @ObservedObject private var excludedHistoryStore = ContinueWatchingExcludedCategoryStore.shared
    @AppStorage("tv_live_layout_mode") private var liveLayoutModeRaw: String = TVLiveLayoutMode.twoColumnList.rawValue

    @State private var filterAdultContent: Bool
    @State private var isRefreshing = false
    @State private var isApplyingFilter = false
    @State private var refreshError: String?

    init(playlist: Playlist, onSwitchPlaylist: @escaping () -> Void) {
        self.playlist = playlist
        self.onSwitchPlaylist = onSwitchPlaylist
        _filterAdultContent = State(initialValue: playlist.filterAdultContent)
    }

    private var excludedCount: Int {
        let types = playlist.kind == .m3u ? ["m3u"] : ["live", "vod", "series"]
        return excludedHistoryStore.totalExcludedCount(playlistId: playlist.id, types: types)
    }

    var body: some View {
        Form {
            Section(L("settings.playlist")) {
                HStack {
                    Text(L("settings.name"))
                    Spacer()
                    Text(playlist.name)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(L("settings.server"))
                    Spacer()
                    Text(playlist.serverURL)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Section(L("tv.live.layout.section")) {
                Picker(L("tv.live.layout.title"), selection: $liveLayoutModeRaw) {
                    ForEach(TVLiveLayoutMode.allCases) { mode in
                        Text(mode.localizedTitle).tag(mode.rawValue)
                    }
                }
            }

            Section {
                NavigationLink {
                    ContinueWatchingExclusionsTVView(playlist: playlist)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("settings.continue_watching_exclusions.title"))
                            Text(L("settings.continue_watching_exclusions.desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if excludedCount > 0 {
                            Text("\(excludedCount)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Toggle(isOn: $filterAdultContent) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("settings.filter_adult.title"))
                        Text(playlist.kind == .m3u
                             ? L("settings.filter_adult.m3u_desc")
                             : L("settings.filter_adult.xtream_desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(isApplyingFilter || isRefreshing)
                .onChange(of: filterAdultContent) { _, newValue in
                    Task { await applyFilterChange(newValue: newValue) }
                }
                if isApplyingFilter {
                    HStack {
                        ProgressView()
                        Text(L("settings.refresh_content"))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L("settings.content_management.title"))
            }

            Section {
                Button {
                    Task { await refreshContent() }
                } label: {
                    HStack {
                        Image(systemName: "arrow.clockwise")
                        Text(L("settings.refresh_content"))
                        Spacer()
                        if isRefreshing {
                            ProgressView()
                        }
                    }
                }
                .disabled(isRefreshing || isApplyingFilter)

                Button {
                    onSwitchPlaylist()
                } label: {
                    HStack {
                        Image(systemName: "rectangle.stack")
                        Text(L("settings.back_to_playlists"))
                    }
                }
            }
        }
        .navigationTitle(L("dashboard.settings"))
        .alert(L("loading.error.title"),
               isPresented: Binding(
                get: { refreshError != nil },
                set: { if !$0 { refreshError = nil } }
               )
        ) {
            Button(L("common.ok")) { refreshError = nil }
        } message: {
            Text(refreshError ?? "")
        }
    }

    @MainActor
    private func refreshContent() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await contentStore.refreshFromNetwork(playlist: playlist)
        } catch {
            refreshError = error.localizedDescription
        }
    }

    @MainActor
    private func applyFilterChange(newValue: Bool) async {
        guard newValue != playlist.filterAdultContent else { return }

        isApplyingFilter = true
        defer { isApplyingFilter = false }

        var updated = playlist
        updated.filterAdultContent = newValue

        do {
            try await AppDatabase.shared.write { db in try updated.save(db) }

            switch updated.kind {
            case .xtream:
                try await contentStore.refreshFromNetwork(playlist: updated)
            case .m3u:
                try await reimportM3U(playlist: updated)
            }
        } catch {
            refreshError = error.localizedDescription
            filterAdultContent = !newValue
        }
    }

    private func reimportM3U(playlist: Playlist) async throws {
        let trimmedURL = playlist.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }

        let rawContent = try await M3UService().fetchRemote(urlString: trimmedURL)
        let parsed = try await M3UParser.parseAsync(rawContent)

        let visibleChannels = playlist.filterAdultContent
            ? parsed.channels.filter { ch in
                if AdultContentFilter.isAdultCategoryName(ch.name) { return false }
                if let group = ch.groupTitle, AdultContentFilter.isAdultCategoryName(group) { return false }
                return true
              }
            : parsed.channels

        try await M3UImporter.replace(
            playlist: playlist,
            channels: visibleChannels,
            epgURL: parsed.epgURL,
            clearServerURL: false
        )
    }
}

// MARK: - Continue Watching Category Exclusions (tvOS)

struct ContinueWatchingExclusionsTVView: View {
    let playlist: Playlist

    private struct CategoryRow: Identifiable, Equatable {
        let id: String
        let name: String
        let count: Int
    }

    @ObservedObject private var store = ContinueWatchingExcludedCategoryStore.shared
    @State private var selectedTab: String = "live"
    @State private var isLoading: Bool = true
    @State private var categoriesByType: [String: [CategoryRow]] = [:]

    private var isM3U: Bool { playlist.kind == .m3u }
    private var activeType: String { isM3U ? "m3u" : selectedTab }

    var body: some View {
        let rows = categoriesByType[activeType] ?? []
        let excluded = store.excludedIds(playlistId: playlist.id, type: activeType)
        let excludedRows = rows.filter { excluded.contains($0.id) }
        let otherRows = rows.filter { !excluded.contains($0.id) }

        Form {
            if !isM3U {
                Section {
                    Picker("", selection: $selectedTab) {
                        Text(L("dashboard.live")).tag("live")
                        Text(L("dashboard.movies")).tag("vod")
                        Text(L("dashboard.series")).tag("series")
                    }
                    .pickerStyle(.segmented)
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
                    Text(L("search.no_results"))
                        .foregroundStyle(.secondary)
                }
            } else {
                if !excludedRows.isEmpty {
                    Section(L("settings.continue_watching_exclusions.excluded_section")) {
                        ForEach(excludedRows) { item in
                            toggleRow(item, isExcluded: true)
                        }
                    }
                }

                if !otherRows.isEmpty {
                    Section(L("settings.continue_watching_exclusions.all_section")) {
                        ForEach(otherRows) { item in
                            toggleRow(item, isExcluded: false)
                        }
                    }
                }
            }
        }
        .navigationTitle(L("settings.continue_watching_exclusions.title"))
        .task { await loadCategories() }
    }

    private func toggleRow(_ item: CategoryRow, isExcluded: Bool) -> some View {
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
            HStack {
                Text(item.name)
                    .lineLimit(1)
                Spacer()
                Text("\(item.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadCategories() async {
        let pid = playlist.id
        let m3uMode = isM3U
        let loaded: [String: [CategoryRow]] = (try? await AppDatabase.shared.read { db in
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
                    arguments: [ContinueWatchingExcludedCategoryStore.ungroupedM3ULabel, pid]
                )
                return ["m3u": rows.compactMap { row in
                    guard let grp: String = row["grp"] else { return nil }
                    return CategoryRow(id: grp, name: grp, count: row["cnt"] ?? 0)
                }]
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
                    arguments: [ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId, pid]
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
                            id: ContinueWatchingExcludedCategoryStore.uncategorizedCategoryId,
                            name: L("category.uncategorized"),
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
