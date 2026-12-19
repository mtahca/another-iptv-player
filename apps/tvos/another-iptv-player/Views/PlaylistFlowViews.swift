import SwiftUI

// MARK: - Add New Server / Playlist Flow (Apple TV Native)

struct PlaylistAddNavigationView: View {
    let existingPlaylistCount: Int
    let onSaved: (Playlist) -> Void
    let onClose: () -> Void

    @State private var selectedKind: PlaylistKind?
    @FocusState private var focusedKind: KindFocus?

    private enum KindFocus: Hashable {
        case xtream, m3u, cancel
    }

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

            if let kind = selectedKind {
                switch kind {
                case .xtream:
                    AddPlaylistView(
                        editingPlaylist: nil,
                        existingPlaylistCount: existingPlaylistCount,
                        onFinished: onSaved,
                        onCancel: { selectedKind = nil }
                    )
                case .m3u:
                    AddM3UPlaylistView(
                        editingPlaylist: nil,
                        existingPlaylistCount: existingPlaylistCount,
                        onFinished: onSaved,
                        onCancel: { selectedKind = nil }
                    )
                }
            } else {
                typeSelectionBody
            }
        }
        .onExitCommand {
            if selectedKind != nil {
                selectedKind = nil
            } else {
                onClose()
            }
        }
    }

    private var typeSelectionBody: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("playlist_type.title"))
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(.white)
                    Text(L("playlist_type.section"))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer()

                let cancelFocused = focusedKind == .cancel
                Button(action: onClose) {
                    Text(L("common.cancel"))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(cancelFocused ? .black : .white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(
                            Capsule()
                                .fill(cancelFocused ? Color.white : Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(AppleTVFlatButtonStyle())
                .scaleEffect(cancelFocused ? 1.04 : 1.0)
                .animation(.easeOut(duration: 0.13), value: cancelFocused)
                .focused($focusedKind, equals: .cancel)
            }

            VStack(spacing: 18) {
                kindOptionCard(
                    icon: "server.rack",
                    title: L("playlist_type.xtream.title"),
                    subtitle: L("playlist_type.xtream.subtitle"),
                    tag: .xtream
                ) {
                    selectedKind = .xtream
                }

                kindOptionCard(
                    icon: "list.bullet.rectangle.portrait",
                    title: L("playlist_type.m3u.title"),
                    subtitle: L("playlist_type.m3u.subtitle"),
                    tag: .m3u
                ) {
                    selectedKind = .m3u
                }
            }

            Spacer()
        }
        .padding(.horizontal, 100)
        .padding(.vertical, 64)
        .onAppear {
            DispatchQueue.main.async {
                focusedKind = .xtream
            }
        }
    }

    private func kindOptionCard(
        icon: String,
        title: String,
        subtitle: String,
        tag: KindFocus,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedKind == tag
        return Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(isFocused ? .black : Color.accentColor)
                    .frame(width: 56, height: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isFocused ? Color.black.opacity(0.08) : Color.white.opacity(0.08))
                    )

                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(isFocused ? .black : .white)
                    Text(subtitle)
                        .font(.system(size: 17))
                        .foregroundStyle(isFocused ? .black.opacity(0.68) : .white.opacity(0.6))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.4))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(isFocused ? Color.white : Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(AppleTVFlatButtonStyle())
        .scaleEffect(isFocused ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.13), value: isFocused)
        .focused($focusedKind, equals: tag)
    }
}

// MARK: - Edit Existing Playlist Container

struct PlaylistEditContainerView: View {
    let playlist: Playlist
    let onSaved: (Playlist) -> Void
    let onClose: () -> Void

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

            if playlist.kind == .m3u {
                AddM3UPlaylistView(
                    editingPlaylist: playlist,
                    existingPlaylistCount: 0,
                    onFinished: onSaved,
                    onCancel: onClose
                )
            } else {
                AddPlaylistView(
                    editingPlaylist: playlist,
                    existingPlaylistCount: 0,
                    onFinished: onSaved,
                    onCancel: onClose
                )
            }
        }
        .onExitCommand { onClose() }
    }
}

struct ModalMaterialBackground<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .ignoresSafeArea()
            content()
        }
    }
}
