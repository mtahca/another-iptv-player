import Nuke
import NukeUI
import SwiftUI

// MARK: - Zero-Chrome Apple TV Button Style

/// Suppresses tvOS's oversized default `.plain` button padding & system halo so
/// custom frosted rows, category pills, and circular player icons maintain exact
/// spacing without overlapping neighbors on focus.
struct AppleTVFlatButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Non-intrusive top-center toast pill for instant action confirmations (e.g. Favorites).
struct TVToastBannerOverlay: View {
    @ObservedObject private var toastCenter = TVToastCenter.shared

    var body: some View {
        VStack {
            if let toast = toastCenter.current {
                HStack(spacing: 12) {
                    Image(systemName: toast.icon)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(toast.accentPink ? .pink : .white)
                    Text(toast.message)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.72), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                .padding(.top, 36)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: toastCenter.current)
    }
}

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
    var onMatchEPG: (() -> Void)? = nil

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text("\(index)")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isFocused ? Color.black.opacity(0.6) : .white.opacity(0.45))
                    .frame(width: 40, alignment: .trailing)

                ChannelLogoBadge(url: logoURL, width: 48, height: 34, cornerRadius: 8)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(name)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(isFocused ? .black : .white)
                            .lineLimit(1)

                        if isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(isFocused ? .red : .pink.opacity(0.9))
                        }
                    }

                    if let current = epg?.current {
                        Text(current.title)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(isFocused ? .black.opacity(0.72) : .white.opacity(0.62))
                            .lineLimit(1)
                    } else if let next = epg?.next {
                        Text("\(L("tv.epg.next_prefix")): \(next.title)")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.45))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 14)

                if let current = epg?.current {
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(current.timeRangeText)
                            .font(.system(size: 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.55))

                        EPGProgressBar(
                            progress: current.progress(),
                            height: 4,
                            trackColor: isFocused ? .black.opacity(0.18) : .white.opacity(0.18),
                            fillColor: .accentColor
                        )
                        .frame(width: 104)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isFocused ? Color.white : Color.white.opacity(0.08),
                        lineWidth: isFocused ? 0 : 0.75
                    )
            )
        }
        .buttonStyle(AppleTVFlatButtonStyle())
        .scaleEffect(isFocused ? 1.012 : 1.0)
        .shadow(color: isFocused ? .black.opacity(0.32) : .clear, radius: 12, y: 5)
        .animation(.easeOut(duration: 0.14), value: isFocused)
        .onPlayPauseCommand {
            onToggleFavorite()
        }
        .contextMenu {
            Button {
                onToggleFavorite()
            } label: {
                Label(
                    isFavorite ? L("favorites.remove") : L("favorites.add"),
                    systemImage: isFavorite ? "heart.slash" : "heart"
                )
            }
            if let onMatchEPG {
                Button(action: onMatchEPG) {
                    Label(L("tv.epg.match_channel"), systemImage: "calendar.badge.clock")
                }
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
    var onMatchEPG: (() -> Void)? = nil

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
        .onPlayPauseCommand {
            onToggleFavorite?()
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
            if let onMatchEPG {
                Button(action: onMatchEPG) {
                    Label(L("tv.epg.match_channel"), systemImage: "calendar.badge.clock")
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

// MARK: - Manual EPG Channel Matcher Sheet

struct EPGChannelMappingTarget: Identifiable, Hashable {
    let streamId: Int
    let channelName: String
    let logoURL: URL?
    var id: Int { streamId }
}

struct EPGChannelMappingSheet: View {
    let target: EPGChannelMappingTarget
    let onClose: () -> Void

    @ObservedObject private var epgService = TVEPGService.shared
    @ObservedObject private var mappingStore = TVEPGMappingStore.shared

    @State private var searchQuery: String = ""
    @FocusState private var focusedCandidateId: String?

    private var currentMappedTarget: TVEPGManualTarget? {
        _ = mappingStore.version
        return epgService.manualMappingTarget(for: target.streamId)
    }

    private var currentMappedName: String? {
        _ = mappingStore.version
        return epgService.manualMappingDisplayName(for: target.streamId)
    }

    private var suggested: [TVEPGMatchCandidate] {
        epgService.suggestedMatchCandidates(for: target.channelName, limit: 12)
    }

    private var filteredAll: [TVEPGMatchCandidate] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = epgService.allMatchCandidates
        if q.isEmpty {
            return Array(all.prefix(100))
        }
        let lowered = q.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let matches = all.filter { cand in
            let n = cand.displayName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            let e = cand.epgId.lowercased()
            return n.contains(lowered) || e.contains(lowered)
        }
        return Array(matches.prefix(100))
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

            VStack(alignment: .leading, spacing: 24) {
                // Header
                HStack(spacing: 18) {
                    ChannelLogoBadge(url: target.logoURL, width: 58, height: 40, cornerRadius: 10)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("tv.epg.match_title"))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.6))
                        Text(target.channelName)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }

                    Spacer()

                    if let mappedName = currentMappedName {
                        Button {
                            epgService.clearManualMapping(streamId: target.streamId)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.circle.fill")
                                Text("\(L("tv.epg.clear_match")) (\(mappedName))")
                                    .lineLimit(1)
                            }
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Color.red.opacity(0.45), in: Capsule())
                        }
                        .buttonStyle(AppleTVFlatButtonStyle())
                    }

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(AppleTVFlatButtonStyle())
                }

                // Search bar
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.white.opacity(0.55))
                    TextField(L("tv.epg.match_search_placeholder"), text: $searchQuery)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !suggested.isEmpty {
                            candidateSection(title: L("tv.epg.match_suggested"), items: suggested)
                        }

                        if filteredAll.isEmpty {
                            Text(L("tv.epg.match_none_found"))
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 220)
                        } else {
                            candidateSection(title: L("tv.epg.match_all"), items: filteredAll)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 52)
        }
        .onExitCommand { onClose() }
    }

    private func candidateSection(title: String, items: [TVEPGMatchCandidate]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))

            LazyVStack(spacing: 8) {
                ForEach(items) { cand in
                    let isFocused = focusedCandidateId == cand.id
                    let isSelected = currentMappedTarget == cand.target
                    let previewEPG = epgService.previewSnapshot(for: cand)
                    let programCount: Int? = {
                        if let cnt = cand.xmltvProgramCount { return cnt }
                        if let snap = previewEPG {
                            return (snap.current != nil ? 1 : 0) + snap.upcoming.count
                        }
                        return nil
                    }()

                    Button {
                        epgService.applyManualMapping(streamId: target.streamId, target: cand.target)
                        onClose()
                    } label: {
                        HStack(spacing: 14) {
                            ChannelLogoBadge(
                                url: cand.logoURL,
                                width: 46,
                                height: 32,
                                cornerRadius: 7
                            )

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 10) {
                                    Text(cand.displayName)
                                        .font(.system(size: 20, weight: .semibold))
                                        .foregroundStyle(isFocused ? .black : .white)
                                        .lineLimit(1)

                                    Text(cand.source == .xmltv ? "XMLTV" : "Xtream")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(
                                            isFocused
                                                ? .black
                                                : (cand.source == .xmltv ? Color.green : Color.cyan)
                                        )
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(
                                            (isFocused
                                                ? Color.black.opacity(0.12)
                                                : (cand.source == .xmltv ? Color.green.opacity(0.18) : Color.cyan.opacity(0.16))),
                                            in: Capsule()
                                        )

                                    if !cand.epgId.isEmpty {
                                        Text(cand.epgId)
                                            .font(.system(size: 14, weight: .medium).monospaced())
                                            .foregroundStyle(isFocused ? .black.opacity(0.6) : .white.opacity(0.5))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(
                                                (isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.10)),
                                                in: Capsule()
                                            )
                                            .lineLimit(1)
                                    }
                                }

                                if let current = previewEPG?.current {
                                    Text("\(current.title)  (\(current.timeRangeText))")
                                        .font(.system(size: 16))
                                        .foregroundStyle(isFocused ? .black.opacity(0.75) : .white.opacity(0.65))
                                        .lineLimit(1)
                                } else if let next = previewEPG?.next {
                                    Text("\(L("tv.epg.next_prefix")): \(next.title)  (\(next.timeRangeText))")
                                        .font(.system(size: 16))
                                        .foregroundStyle(isFocused ? .black.opacity(0.65) : .white.opacity(0.5))
                                        .lineLimit(1)
                                } else if programCount == 0 {
                                    Text(L("tv.epg.no_data_badge"))
                                        .font(.system(size: 15))
                                        .foregroundStyle(isFocused ? .black.opacity(0.5) : .orange.opacity(0.75))
                                }
                            }

                            Spacer(minLength: 12)

                            if let count = programCount {
                                Text(count > 0 ? L("tv.epg.programs_count", count) : L("tv.epg.no_data_badge"))
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(
                                        isFocused
                                            ? .black.opacity(0.7)
                                            : (count > 0 ? .green.opacity(0.85) : .white.opacity(0.4))
                                    )
                            }

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(isFocused ? .black : Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    isFocused
                                        ? Color.white
                                        : (isSelected ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.06))
                                )
                        )
                    }
                    .buttonStyle(AppleTVFlatButtonStyle())
                    .focused($focusedCandidateId, equals: cand.id)
                    .onAppear {
                        epgService.requestPreviewIfNeeded(for: cand)
                    }
                }
            }
        }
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
