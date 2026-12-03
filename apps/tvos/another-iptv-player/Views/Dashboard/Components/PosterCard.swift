import Nuke
import NukeUI
import SwiftUI

// MARK: - Shared Apple TV Compact Channel Visual Primitives

/// Downsampled, crisp channel logo badge. Decodes giant provider PNGs into a
/// small 2× bitmap off the main thread so scrolling 10,000+ channels stays 60fps.
struct ChannelLogoBadge: View {
    let url: URL?
    var width: CGFloat = 48
    var height: CGFloat = 34
    var cornerRadius: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                )

            if let url {
                LazyImage(url: url) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4)
                    } else {
                        placeholderIcon
                    }
                }
                .processors([
                    ImageProcessors.Resize(
                        size: CGSize(width: width * 2, height: height * 2),
                        contentMode: .aspectFit
                    )
                ])
            } else {
                placeholderIcon
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholderIcon: some View {
        Image(systemName: "tv")
            .font(.system(size: min(height * 0.44, 16), weight: .medium))
            .foregroundStyle(.white.opacity(0.32))
    }
}

/// Thin Apple-style EPG progress bar.
struct EPGProgressBar: View {
    let progress: Double
    var height: CGFloat = 4
    var trackColor: Color = .white.opacity(0.18)
    var fillColor: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                Capsule()
                    .fill(fillColor)
                    .frame(width: max(0, geo.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

// MARK: - 2-Column Compact Live Channel Row (TiviMate speed + Apple Glass)

struct LiveChannelRow: View {
    let index: Int
    let name: String
    let logoURL: URL?
    let epg: TVEPGSnapshot?
    let isFavorite: Bool
    let isFocused: Bool
    let action: () -> Void
    let onToggleFavorite: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Text("\(index)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isFocused ? Color.black.opacity(0.65) : .white.opacity(0.45))
                    .frame(width: 44, alignment: .trailing)

                ChannelLogoBadge(url: logoURL, width: 52, height: 36, cornerRadius: 8)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(name)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(isFocused ? .black : .white)
                            .lineLimit(1)

                        if isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(isFocused ? .red : .pink.opacity(0.9))
                        }
                    }

                    if let current = epg?.current {
                        Text(current.title)
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(isFocused ? .black.opacity(0.72) : .white.opacity(0.62))
                            .lineLimit(1)
                    } else if let next = epg?.next {
                        Text("\(L("tv.epg.next_prefix")): \(next.title)")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(isFocused ? .black.opacity(0.62) : .white.opacity(0.45))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 16)

                if let current = epg?.current {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(current.timeRangeText)
                            .font(.system(size: 16, weight: .medium).monospacedDigit())
                            .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.55))

                        EPGProgressBar(
                            progress: current.progress(),
                            height: 4,
                            trackColor: isFocused ? .black.opacity(0.18) : .white.opacity(0.18),
                            fillColor: isFocused ? .accentColor : .accentColor
                        )
                        .frame(width: 110)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white : Color.white.opacity(0.08),
                        lineWidth: isFocused ? 0 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .scaleEffect(isFocused ? 1.015 : 1.0)
        .shadow(color: isFocused ? .black.opacity(0.35) : .clear, radius: 14, y: 6)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .contextMenu {
            Button {
                onToggleFavorite()
            } label: {
                Label(
                    isFavorite ? L("favorites.remove") : L("favorites.add"),
                    systemImage: isFavorite ? "heart.slash" : "heart"
                )
            }
        }
    }
}

// MARK: - Extra-Compact Channel Card (Smaller than UHF, Apple Glass)

struct CompactChannelCard: View {
    let title: String
    let logoURL: URL?
    let epg: TVEPGSnapshot?
    var isFavorite: Bool = false
    var cardWidth: CGFloat = 208
    let action: () -> Void
    var onToggleFavorite: (() -> Void)? = nil

    private var cardHeight: CGFloat { 92 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: action) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.12), Color.white.opacity(0.05)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    if let logoURL {
                        LazyImage(url: logoURL) { state in
                            if let image = state.image {
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: cardWidth * 0.54, maxHeight: 42)
                            } else {
                                placeholderIcon
                            }
                        }
                        .processors([
                            ImageProcessors.Resize(
                                size: CGSize(width: cardWidth, height: 96),
                                contentMode: .aspectFit
                            )
                        ])
                    } else {
                        placeholderIcon
                    }

                    if isFavorite {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.pink)
                                    .padding(6)
                                    .background(.black.opacity(0.45), in: Circle())
                                    .padding(8)
                            }
                            Spacer()
                        }
                    }

                    if let current = epg?.current {
                        VStack {
                            Spacer()
                            EPGProgressBar(
                                progress: current.progress(),
                                height: 3,
                                trackColor: .white.opacity(0.20),
                                fillColor: .accentColor
                            )
                            .padding(.horizontal, 10)
                            .padding(.bottom, 7)
                        }
                    }
                }
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.card)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let current = epg?.current {
                    Text(current.title)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            .frame(width: cardWidth, alignment: .leading)
        }
        .contextMenu {
            if let onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Label(
                        isFavorite ? L("favorites.remove") : L("favorites.add"),
                        systemImage: isFavorite ? "heart.slash" : "heart"
                    )
                }
            }
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: "tv")
            .font(.system(size: 26, weight: .medium))
            .foregroundStyle(.white.opacity(0.32))
    }
}

// MARK: - Portrait Poster Card (Movies & Series)

struct PosterCard: View {
    let title: String
    let subtitle: String?
    let imageURL: URL?
    var posterWidth: CGFloat = 230
    var isFavorite: Bool = false
    let action: () -> Void
    var onToggleFavorite: (() -> Void)? = nil

    private var posterHeight: CGFloat { posterWidth * 1.5 }

    var body: some View {
        VStack(alignment: .center, spacing: 10) {
            Button(action: action) {
                ZStack(alignment: .topTrailing) {
                    posterImage
                        .frame(width: posterWidth, height: posterHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.pink)
                            .padding(8)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(10)
                    }
                }
            }
            .buttonStyle(.card)

            VStack(alignment: .center, spacing: 4) {
                Text(title)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                }
            }
            .frame(width: posterWidth)
        }
        .contextMenu {
            if let onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Label(
                        isFavorite ? L("favorites.remove") : L("favorites.add"),
                        systemImage: isFavorite ? "heart.slash" : "heart"
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var posterImage: some View {
        if let url = imageURL {
            LazyImage(url: url) { state in
                if let image = state.image {
                    image.resizable().scaledToFill()
                } else if state.error != nil {
                    placeholder
                } else {
                    placeholder.overlay { ProgressView() }
                }
            }
            .processors([
                ImageProcessors.Resize(
                    size: CGSize(width: posterWidth * 2, height: posterHeight * 2),
                    contentMode: .aspectFill
                )
            ])
            .clipped()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .overlay {
                Image(systemName: "film")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
            }
    }
}

/// Compact landscape channel card kept for Search results and general shelves.
struct ChannelCard: View {
    let title: String
    let subtitle: String?
    let imageURL: URL?
    let action: () -> Void

    var body: some View {
        CompactChannelCard(
            title: title,
            logoURL: imageURL,
            epg: nil,
            cardWidth: 216,
            action: action
        )
    }
}
