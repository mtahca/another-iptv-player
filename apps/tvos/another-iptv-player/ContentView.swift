import SwiftUI
import GRDBQuery
import GRDB

struct ContentView: View {
    @Query<PlaylistRequest> private var playlists: [Playlist]?

    init() {
        _playlists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    @State private var selectedPlaylist: Playlist?
    @State private var showPlaylistSwitcher = false
    @State private var showWelcomeAdd = false
    @State private var hasCompletedStartupCheck = false
    @State private var hasAttemptedAutoLoad = false
    @Environment(\.appDatabase) private var appDatabase

    private let lastPlaylistKey = "lastPlaylistId"

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if hasCompletedStartupCheck {
                baseLayer
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: selectedPlaylist?.id)
        .task {
            let didReset = await TVPlaylistCleanup.performOneTimeLegacyResetIfNeeded(database: appDatabase)
            if didReset {
                selectedPlaylist = nil
            }
            hasCompletedStartupCheck = true
            if let playlists {
                attemptAutoLoad(playlists)
            }
        }
        .onChange(of: playlists) { _, newList in
            guard hasCompletedStartupCheck, let newList else { return }
            attemptAutoLoad(newList)
            reconcileSelection(with: newList)
        }
        // Native fullScreenCover modals prevent focus leaks into DashboardView underneath!
        .fullScreenCover(isPresented: $showPlaylistSwitcher) {
            PlaylistSwitcherView(
                playlists: playlists ?? [],
                currentPlaylistId: selectedPlaylist?.id,
                onSelect: { pick($0) },
                onSaved: { saved in
                    pick(saved)
                },
                onDelete: { playlist in
                    Task {
                        await TVPlaylistCleanup.deletePlaylist(id: playlist.id, database: appDatabase)
                        TVToastCenter.shared.show(icon: "trash", message: L("tv.playlist.deleted_toast"))
                    }
                },
                onClose: { showPlaylistSwitcher = false }
            )
        }
        .fullScreenCover(isPresented: $showWelcomeAdd) {
            PlaylistAddNavigationView(
                existingPlaylistCount: playlists?.count ?? 0,
                onSaved: { saved in
                    showWelcomeAdd = false
                    pick(saved)
                },
                onClose: { showWelcomeAdd = false }
            )
        }
    }

    @ViewBuilder
    private var baseLayer: some View {
        if let playlist = selectedPlaylist {
            DashboardView(playlist: playlist, onSwitchPlaylist: {
                showPlaylistSwitcher = true
            })
            .id(playlist.id)
            .transition(.opacity)
        } else if (playlists?.isEmpty ?? true) {
            welcomeView
        } else {
            Color.clear
        }
    }

    private var welcomeView: some View {
        VStack(spacing: 24) {
            Image(systemName: "tv.badge.wifi")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(Color.accentColor)

            Text("Odin Stream")
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            Text(L("playlists.empty.message"))
                .font(.title3)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 680)

            Button {
                showWelcomeAdd = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .bold))
                    Text(L("playlists.empty.add_button"))
                        .font(.system(size: 22, weight: .semibold))
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 16)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }
        .padding(60)
    }

    private func attemptAutoLoad(_ list: [Playlist]) {
        guard !hasAttemptedAutoLoad else { return }
        hasAttemptedAutoLoad = true
        guard !list.isEmpty else { return }

        if let lastIdString = UserDefaults.standard.string(forKey: lastPlaylistKey),
           let lastId = UUID(uuidString: lastIdString),
           let playlist = list.first(where: { $0.id == lastId }) {
            selectedPlaylist = playlist
        } else {
            selectedPlaylist = list.first
            persistSelection(list.first)
        }
    }

    private func reconcileSelection(with list: [Playlist]) {
        if let current = selectedPlaylist {
            if let refreshed = list.first(where: { $0.id == current.id }) {
                if refreshed != current {
                    selectedPlaylist = refreshed
                }
            } else {
                selectedPlaylist = list.first
                persistSelection(list.first)
                if list.isEmpty {
                    showPlaylistSwitcher = false
                }
            }
        } else if let first = list.first, hasAttemptedAutoLoad {
            selectedPlaylist = first
            persistSelection(first)
        }
    }

    private func pick(_ playlist: Playlist) {
        withAnimation(.easeInOut(duration: 0.25)) {
            selectedPlaylist = playlist
            showPlaylistSwitcher = false
        }
        persistSelection(playlist)
    }

    private func persistSelection(_ playlist: Playlist?) {
        if let playlist = playlist {
            UserDefaults.standard.set(playlist.id.uuidString, forKey: lastPlaylistKey)
        } else {
            UserDefaults.standard.removeObject(forKey: lastPlaylistKey)
        }
    }
}

#Preview {
    ContentView()
        .environment(\.appDatabase, .empty())
}
