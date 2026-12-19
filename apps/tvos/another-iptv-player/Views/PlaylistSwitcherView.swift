import SwiftUI

/// Full-screen Apple TV server/playlist manager with explicit, directly focusable
/// Select, Edit, Delete, and Add New Server actions (no hidden context-menu-only
/// delete or unreachable tvOS navigation toolbar buttons).
struct PlaylistSwitcherView: View {
    let playlists: [Playlist]
    let currentPlaylistId: UUID?
    let onSelect: (Playlist) -> Void
    let onSaved: (Playlist) -> Void
    let onDelete: (Playlist) -> Void
    let onClose: () -> Void

    @State private var modalRoute: PlaylistFullScreen?
    @State private var playlistToDelete: Playlist?
    @State private var showingDeleteAlert = false

    private enum SwitcherFocus: Hashable {
        case addNew
        case close
        case select(UUID)
        case edit(UUID)
        case delete(UUID)
    }

    @FocusState private var focusedItem: SwitcherFocus?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.11),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 28) {
                // Header with direct Add & Close actions
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("playlists.title"))
                            .font(.system(size: 36, weight: .bold))
                            .foregroundStyle(.white)
                        Text("\(playlists.count)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.5))
                    }

                    Spacer()

                    let addFocused = focusedItem == .addNew
                    Button {
                        modalRoute = .add
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus")
                                .font(.system(size: 18, weight: .bold))
                            Text(L("tv.playlist.add_new"))
                                .font(.system(size: 20, weight: .semibold))
                        }
                        .foregroundStyle(addFocused ? .black : .white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 13)
                        .background(
                            Capsule()
                                .fill(addFocused ? Color.white : Color.accentColor.opacity(0.82))
                        )
                    }
                    .buttonStyle(AppleTVFlatButtonStyle())
                    .scaleEffect(addFocused ? 1.04 : 1.0)
                    .animation(.easeOut(duration: 0.13), value: addFocused)
                    .focused($focusedItem, equals: .addNew)

                    if !playlists.isEmpty {
                        let closeFocused = focusedItem == .close
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(closeFocused ? .black : .white)
                                .frame(width: 52, height: 52)
                                .background(
                                    Circle()
                                        .fill(closeFocused ? Color.white : Color.white.opacity(0.14))
                                )
                        }
                        .buttonStyle(AppleTVFlatButtonStyle())
                        .scaleEffect(closeFocused ? 1.08 : 1.0)
                        .animation(.easeOut(duration: 0.13), value: closeFocused)
                        .focused($focusedItem, equals: .close)
                    }
                }
                .focusSection()

                if playlists.isEmpty {
                    VStack(spacing: 20) {
                        Image(systemName: "tv.badge.wifi")
                            .font(.system(size: 64))
                            .foregroundStyle(.white.opacity(0.4))
                        Text(L("playlists.empty.title"))
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L("playlists.empty.message"))
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 640)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 14) {
                            ForEach(playlists) { playlist in
                                playlistRow(playlist)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .focusSection()
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 52)
        }
        .onAppear {
            DispatchQueue.main.async {
                if let current = currentPlaylistId, playlists.contains(where: { $0.id == current }) {
                    focusedItem = .select(current)
                } else if let first = playlists.first {
                    focusedItem = .select(first.id)
                } else {
                    focusedItem = .addNew
                }
            }
        }
        .onExitCommand {
            if !playlists.isEmpty {
                onClose()
            }
        }
        .fullScreenCover(item: $modalRoute) { route in
            switch route {
            case .add:
                PlaylistAddNavigationView(
                    existingPlaylistCount: playlists.count,
                    onSaved: { newPlaylist in
                        modalRoute = nil
                        onSaved(newPlaylist)
                    },
                    onClose: { modalRoute = nil }
                )
            case .edit(let playlist):
                PlaylistEditContainerView(
                    playlist: playlist,
                    onSaved: { updated in
                        modalRoute = nil
                        onSaved(updated)
                    },
                    onClose: { modalRoute = nil }
                )
            }
        }
        .alert(L("playlists.delete.title"), isPresented: $showingDeleteAlert) {
            Button(L("common.delete"), role: .destructive) {
                if let target = playlistToDelete {
                    onDelete(target)
                }
                playlistToDelete = nil
            }
            Button(L("common.cancel"), role: .cancel) {
                playlistToDelete = nil
            }
        } message: {
            Text(L("playlists.delete.message"))
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        let isActive = playlist.id == currentPlaylistId
        let isSelectFocused = focusedItem == .select(playlist.id)
        let isEditFocused = focusedItem == .edit(playlist.id)
        let isDeleteFocused = focusedItem == .delete(playlist.id)

        return HStack(spacing: 14) {
            // Select / Open server button
            Button {
                onSelect(playlist)
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: playlist.kind == .m3u ? "list.bullet.rectangle.portrait" : "server.rack")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(isSelectFocused ? .black : Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelectFocused ? Color.black.opacity(0.08) : Color.white.opacity(0.08))
                        )

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 10) {
                            Text(playlist.name)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(isSelectFocused ? .black : .white)
                                .lineLimit(1)

                            Text(playlist.kind == .m3u ? "M3U" : "Xtream")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(isSelectFocused ? .black.opacity(0.7) : .white.opacity(0.75))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(
                                    (isSelectFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.12)),
                                    in: Capsule()
                                )

                            if isActive {
                                Text(L("tv.playlist.active_badge"))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(isSelectFocused ? .white : .green)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(
                                        (isSelectFocused ? Color.green : Color.green.opacity(0.20)),
                                        in: Capsule()
                                    )
                            }
                        }

                        Text(playlist.serverURL.isEmpty ? L("playlists.local_file") : playlist.serverURL)
                            .font(.system(size: 16))
                            .foregroundStyle(isSelectFocused ? .black.opacity(0.68) : .white.opacity(0.58))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 12)

                    Image(systemName: isActive ? "checkmark.circle.fill" : "chevron.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isSelectFocused ? .black : (isActive ? .green : .white.opacity(0.45)))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            isSelectFocused
                                ? Color.white
                                : (isActive ? Color.white.opacity(0.12) : Color.white.opacity(0.06))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            isSelectFocused ? Color.white : (isActive ? Color.green.opacity(0.45) : Color.white.opacity(0.10)),
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(AppleTVFlatButtonStyle())
            .scaleEffect(isSelectFocused ? 1.012 : 1.0)
            .animation(.easeOut(duration: 0.13), value: isSelectFocused)
            .focused($focusedItem, equals: .select(playlist.id))

            // Explicit Edit button
            Button {
                modalRoute = .edit(playlist)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "pencil")
                        .font(.system(size: 18, weight: .semibold))
                    Text(L("common.edit"))
                        .font(.system(size: 18, weight: .semibold))
                }
                .foregroundStyle(isEditFocused ? .black : .white)
                .padding(.horizontal, 20)
                .frame(height: 76)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(isEditFocused ? Color.white : Color.white.opacity(0.10))
                )
            }
            .buttonStyle(AppleTVFlatButtonStyle())
            .scaleEffect(isEditFocused ? 1.04 : 1.0)
            .animation(.easeOut(duration: 0.13), value: isEditFocused)
            .focused($focusedItem, equals: .edit(playlist.id))

            // Explicit Delete button
            Button {
                playlistToDelete = playlist
                showingDeleteAlert = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.system(size: 18, weight: .semibold))
                    Text(L("common.delete"))
                        .font(.system(size: 18, weight: .semibold))
                }
                .foregroundStyle(isDeleteFocused ? .white : .red)
                .padding(.horizontal, 20)
                .frame(height: 76)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(isDeleteFocused ? Color.red : Color.red.opacity(0.16))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.red.opacity(isDeleteFocused ? 1 : 0.35), lineWidth: 1)
                )
            }
            .buttonStyle(AppleTVFlatButtonStyle())
            .scaleEffect(isDeleteFocused ? 1.04 : 1.0)
            .animation(.easeOut(duration: 0.13), value: isDeleteFocused)
            .focused($focusedItem, equals: .delete(playlist.id))
        }
    }
}
