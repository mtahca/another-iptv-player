import Combine
import Foundation

enum XtreamError: LocalizedError {
    case invalidURL(String)
    case networkError(Error)
    case unauthenticated
    case decodingError(Error)
    case serverError(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return L("misc.xtream.invalid_url", url)
        case .networkError(let error): return L("net.error.network", error.localizedDescription)
        case .unauthenticated: return L("misc.xtream.auth_error")
        case .decodingError(let error): return L("misc.xtream.decode_error", error.localizedDescription)
        case .serverError(let status): return L("misc.xtream.server_error", status)
        }
    }
}

class XtreamAPIClient {
    private let playlist: Playlist
    private let urlSession: URLSession
    
    init(playlist: Playlist, urlSession: URLSession = .shared) {
        self.playlist = playlist
        self.urlSession = urlSession
    }
    
    // Auto-formatting the base URL
    private func getBaseURLComponents() -> URLComponents {
        var baseString = playlist.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if !baseString.lowercased().hasPrefix("http://") && !baseString.lowercased().hasPrefix("https://") {
            baseString = "http://\(baseString)"
        }
        
        if baseString.hasSuffix("/") {
            baseString.removeLast()
        }
        
        if !baseString.lowercased().hasSuffix("player_api.php") {
             baseString += "/player_api.php"
        }
        
        // Remove spaces inside URL just in case
        baseString = baseString.replacingOccurrences(of: " ", with: "")
        
        var comps = URLComponents(string: baseString) ?? URLComponents()
        
        comps.queryItems = [
            URLQueryItem(name: "username", value: playlist.username.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "password", value: playlist.password.trimmingCharacters(in: .whitespacesAndNewlines))
        ]
        
        return comps
    }
    
    private func fetch<T: Decodable>(action: String? = nil, queryItems: [URLQueryItem] = []) async throws -> T {
        var comps = getBaseURLComponents()
        
        if let action = action {
            comps.queryItems?.append(URLQueryItem(name: "action", value: action))
        }
        
        if !queryItems.isEmpty {
            comps.queryItems?.append(contentsOf: queryItems)
        }
        
        guard let url = comps.url else {
            throw XtreamError.invalidURL(comps.string ?? "Bilinmeyen URL")
        }

        
        do {
            let (data, response) = try await urlSession.data(from: url)

            #if DEBUG
            if url.absoluteString.contains("action=get_series_info"),
               let jsonString = String(data: data, encoding: .utf8) {
                print("--- [DEBUG] SERIES INFO RAW RESPONSE START ---")
                print("URL: \(url.absoluteString)")
                print("JSON: \(jsonString)")
                print("--- [DEBUG] SERIES INFO RAW RESPONSE END ---")
            }
            #endif

            if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                 throw XtreamError.serverError("HTTP \(httpResponse.statusCode)")
            }

            do {
                let decoder = JSONDecoder()
                return try decoder.decode(T.self, from: data)
            } catch(let error) {
                #if DEBUG
                print("--- DECODING ERROR ---")
                print("URL: \(url)")
                if let jsonString = String(data: data, encoding: .utf8) {
                    print("RAW DATA: \(jsonString)")
                }
                print("ERROR: \(error)")
                print("--- END ERROR ---")
                #endif
                throw XtreamError.decodingError(error)
            }
        } catch let error as XtreamError {
            throw error
        } catch {
            throw XtreamError.networkError(error)
        }
    }
    
    // MARK: - API Methods
    
    func verify() async throws -> XtreamAuthResponse {
        // Just the base query items, no action for login/verify
        let response: XtreamAuthResponse = try await fetch()
        
        // Check if userInfo is nil, that usually means unauthorized in Xtream
        if response.userInfo == nil || response.userInfo?.auth == 0 {
            throw XtreamError.unauthenticated
        }
        
        return response
    }
    
    func getLiveCategories() async throws -> [XtreamCategory] {
        let failable: [FailableDecodable<XtreamCategory>] = try await fetch(action: "get_live_categories")
        return failable.compactMap { $0.base }
    }
    
    func getVODCategories() async throws -> [XtreamCategory] {
        let failable: [FailableDecodable<XtreamCategory>] = try await fetch(action: "get_vod_categories")
        return failable.compactMap { $0.base }
    }
    
    func getSeriesCategories() async throws -> [XtreamCategory] {
        let failable: [FailableDecodable<XtreamCategory>] = try await fetch(action: "get_series_categories")
        return failable.compactMap { $0.base }
    }
    
    func getLiveStreams(categoryId: String? = nil) async throws -> [XtreamLiveStream] {
        var queryItems: [URLQueryItem] = []
        if let catId = categoryId {
            queryItems.append(URLQueryItem(name: "category_id", value: catId))
        }
        let failable: [FailableDecodable<XtreamLiveStream>] = try await fetch(action: "get_live_streams", queryItems: queryItems)
        return failable.compactMap { $0.base }
    }
    
    func getVODStreams(categoryId: String? = nil) async throws -> [XtreamVODStream] {
        var queryItems: [URLQueryItem] = []
        if let catId = categoryId {
            queryItems.append(URLQueryItem(name: "category_id", value: catId))
        }
        let failable: [FailableDecodable<XtreamVODStream>] = try await fetch(action: "get_vod_streams", queryItems: queryItems)
        return failable.compactMap { $0.base }
    }
    
    func getSeries(categoryId: String? = nil) async throws -> [XtreamSeries] {
        var queryItems: [URLQueryItem] = []
        if let catId = categoryId {
            queryItems.append(URLQueryItem(name: "category_id", value: catId))
        }
        let failable: [FailableDecodable<XtreamSeries>] = try await fetch(action: "get_series", queryItems: queryItems)
        return failable.compactMap { $0.base }
    }
    
    func getSeriesInfo(seriesId: Int) async throws -> XtreamSeriesInfoResponse {
        var queryItems: [URLQueryItem] = []
        queryItems.append(URLQueryItem(name: "series_id", value: String(seriesId)))
        return try await fetch(action: "get_series_info", queryItems: queryItems)
    }

    func getVODInfo(vodId: Int) async throws -> XtreamVODInfoResponse {
        var queryItems: [URLQueryItem] = []
        queryItems.append(URLQueryItem(name: "vod_id", value: String(vodId)))
        return try await fetch(action: "get_vod_info", queryItems: queryItems)
    }

    func getShortEPG(streamId: Int, limit: Int = 4) async throws -> [XtreamShortEPGListing] {
        let queryItems = [
            URLQueryItem(name: "stream_id", value: String(streamId)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        let response: XtreamShortEPGResponse = try await fetch(action: "get_short_epg", queryItems: queryItems)
        return response.epgListings
    }

}

// MARK: - Lightweight On-Demand EPG for Apple TV

nonisolated struct XtreamShortEPGResponse: Decodable, Sendable {
    let epgListings: [XtreamShortEPGListing]

    enum CodingKeys: String, CodingKey {
        case epgListings = "epg_listings"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([FailableDecodable<XtreamShortEPGListing>].self, forKey: .epgListings)) ?? nil
        epgListings = (raw ?? []).compactMap { $0.base }
    }
}

nonisolated struct XtreamShortEPGListing: Decodable, Sendable {
    let title: String?
    let description: String?
    let startTimestamp: Int?
    let stopTimestamp: Int?
    let start: String?
    let end: String?

    enum CodingKeys: String, CodingKey {
        case title, description, start, end
        case startTimestamp = "start_timestamp"
        case stopTimestamp = "stop_timestamp"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        title = container?.decodeFlexibleStringIfPresent(forKey: .title)
        description = container?.decodeFlexibleStringIfPresent(forKey: .description)
        startTimestamp = container?.decodeFlexibleIntIfPresent(forKey: .startTimestamp)
        stopTimestamp = container?.decodeFlexibleIntIfPresent(forKey: .stopTimestamp)
        start = container?.decodeFlexibleStringIfPresent(forKey: .start)
        end = container?.decodeFlexibleStringIfPresent(forKey: .end)
    }

    var decodedTitle: String {
        (title?.tvEPGDecodedBase64OrSelf ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var decodedDescription: String? {
        let raw = (description?.tvEPGDecodedBase64OrSelf ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }
}

nonisolated private extension String {
    var tvEPGDecodedBase64OrSelf: String {
        let s = self
        guard !s.isEmpty, s.utf8.count % 4 == 0 else { return s }
        for b in s.utf8 {
            let isUpper = b >= 0x41 && b <= 0x5A
            let isLower = b >= 0x61 && b <= 0x7A
            let isDigit = b >= 0x30 && b <= 0x39
            let isSym = b == 0x2B || b == 0x2F || b == 0x3D
            if !(isUpper || isLower || isDigit || isSym) { return s }
        }
        guard let data = Data(base64Encoded: s),
              let decoded = String(data: data, encoding: .utf8) else { return s }
        for scalar in decoded.unicodeScalars {
            let v = scalar.value
            if v < 0x20, v != 0x09, v != 0x0A, v != 0x0D { return s }
        }
        return decoded
    }
}

nonisolated struct TVEPGProgram: Identifiable, Hashable, Sendable {
    let title: String
    let description: String?
    let start: Date
    let end: Date

    var id: String { "\(Int(start.timeIntervalSince1970))_\(title)" }

    func progress(at now: Date = Date()) -> Double {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(start)
        return min(max(elapsed / total, 0), 1)
    }

    func remainingMinutes(at now: Date = Date()) -> Int {
        max(0, Int(ceil(end.timeIntervalSince(now) / 60)))
    }

    var startTimeText: String {
        Self.formatTime(start)
    }

    var timeRangeText: String {
        "\(Self.formatTime(start)) – \(Self.formatTime(end))"
    }

    private static func formatTime(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let h = comps.hour ?? 0
        let m = comps.minute ?? 0
        return String(format: "%02d:%02d", h, m)
    }
}

nonisolated struct TVEPGSnapshot: Equatable, Sendable {
    let current: TVEPGProgram?
    let upcoming: [TVEPGProgram]
    let fetchedAt: Date

    var next: TVEPGProgram? { upcoming.first }
    var isEmpty: Bool { current == nil && upcoming.isEmpty }
}

/// Persistent per-playlist manual EPG channel overrides (`targetStreamId -> sourceStreamId`).
@MainActor
final class TVEPGMappingStore: ObservableObject {
    static let shared = TVEPGMappingStore()

    @Published private(set) var version: Int = 0
    private let defaults = UserDefaults.standard

    private func storageKey(for playlistId: UUID) -> String {
        "tv_epg_channel_mappings.\(playlistId.uuidString)"
    }

    func mappings(for playlistId: UUID) -> [Int: Int] {
        guard let raw = defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: Int] else {
            return [:]
        }
        var out: [Int: Int] = [:]
        out.reserveCapacity(raw.count)
        for (k, v) in raw {
            if let keyInt = Int(k) { out[keyInt] = v }
        }
        return out
    }

    func mappedSource(playlistId: UUID, for streamId: Int) -> Int? {
        mappings(for: playlistId)[streamId]
    }

    func setMapping(playlistId: UUID, streamId: Int, sourceStreamId: Int) {
        var dict = (defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: Int]) ?? [:]
        dict[String(streamId)] = sourceStreamId
        defaults.set(dict, forKey: storageKey(for: playlistId))
        version &+= 1
    }

    func clearMapping(playlistId: UUID, streamId: Int) {
        var dict = (defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: Int]) ?? [:]
        guard dict.removeValue(forKey: String(streamId)) != nil else { return }
        defaults.set(dict, forKey: storageKey(for: playlistId))
        version &+= 1
    }
}

/// Normalizes IPTV channel names so variants like "TR: BEIN SPORTS 1 4K RAW" and
/// "beIN Sports 1 HD" match cleanly for automatic & suggested EPG matching.
nonisolated enum TVEPGNameNormalizer {
    private static let noiseTokens: Set<String> = [
        "tr", "tur", "turkey", "uk", "us", "usa", "en", "de", "fr", "es", "it", "nl", "ar",
        "4k", "uhd", "fhd", "hd", "sd", "hevc", "h265", "h264", "raw", "vip", "ultra",
        "50fps", "60fps", "25fps", "backup", "yedek", "alt", "new", "yeni", "low", "high",
        "hq", "lq", "fullhd", "1080p", "720p", "2160p", "hdr", "dolby", "atmos",
    ]

    static func normalize(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "tr_TR"))
            .lowercased()
        // Replace punctuation/separators with spaces
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                cleaned.append(ch)
            } else {
                cleaned.append(" ")
            }
        }
        let tokens = cleaned
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty && !noiseTokens.contains($0) }
        return tokens.joined(separator: " ")
    }

    static func similarityScore(target: String, candidate: String) -> Int {
        let a = normalize(target)
        let b = normalize(candidate)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1000 }
        if b.contains(a) || a.contains(b) { return 700 - abs(a.count - b.count) * 4 }
        let aTokens = Set(a.split(separator: " ").map(String.init))
        let bTokens = Set(b.split(separator: " ").map(String.init))
        let overlap = aTokens.intersection(bTokens).count
        guard overlap > 0 else { return 0 }
        return overlap * 180 - abs(aTokens.count - bTokens.count) * 20
    }
}

/// Fast, non-blocking, rate-limited short-EPG cache for Apple TV.
/// Supports automatic sibling channel fallback for unmapped 4K/HD/RAW duplicates
/// AND persistent manual EPG channel matching via `TVEPGMappingStore`.
@MainActor
final class TVEPGService: ObservableObject {
    static let shared = TVEPGService()

    @Published private(set) var snapshots: [Int: TVEPGSnapshot] = [:]

    private(set) var activePlaylist: Playlist?
    private var inFlight: Set<Int> = []
    private var pendingQueue: [Int] = []
    private var activeWorkers = 0
    private let maxConcurrentRequests = 4

    /// Catalog indices built once when live streams load so EPG fallback & suggestions are O(1)/instant.
    private var streamsById: [Int: DBLiveStream] = [:]
    private var epgEnabledByNormalizedName: [String: [DBLiveStream]] = [:]
    private(set) var epgCandidateStreams: [DBLiveStream] = []

    private let hitTTL: TimeInterval = 600   // 10 min
    private let missTTL: TimeInterval = 180  // 3 min

    private let epgSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    func configure(playlist: Playlist) {
        if activePlaylist?.id == playlist.id { return }
        activePlaylist = playlist
        snapshots.removeAll()
        inFlight.removeAll()
        pendingQueue.removeAll()
        streamsById.removeAll()
        epgEnabledByNormalizedName.removeAll()
        epgCandidateStreams.removeAll()
    }

    /// Indexes loaded live streams so unmapped channels can automatically borrow EPG
    /// from an EPG-enabled sibling (e.g. `TRT 1 4K` -> `TRT 1 HD`) and the manual
    /// EPG matcher can rank candidate EPG channels instantaneously.
    func indexCatalog(liveStreams: [LiveStreamWithCategory]) {
        var byId: [Int: DBLiveStream] = [:]
        byId.reserveCapacity(liveStreams.count)

        var byNorm: [String: [DBLiveStream]] = [:]
        var seenEpgIds: Set<String> = []
        var uniqueCandidates: [DBLiveStream] = []

        for entry in liveStreams {
            let s = entry.stream
            byId[s.streamId] = s

            let epgId = (s.epgChannelId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !epgId.isEmpty else { continue }

            let norm = TVEPGNameNormalizer.normalize(s.name)
            if !norm.isEmpty {
                byNorm[norm, default: []].append(s)
            }
            let dedupKey = epgId.lowercased()
            if seenEpgIds.insert(dedupKey).inserted {
                uniqueCandidates.append(s)
            }
        }

        streamsById = byId
        epgEnabledByNormalizedName = byNorm
        epgCandidateStreams = uniqueCandidates
    }

    func resolvedSourceStreamId(for streamId: Int) -> Int {
        if let pid = activePlaylist?.id,
           let manual = TVEPGMappingStore.shared.mappedSource(playlistId: pid, for: streamId) {
            return manual
        }
        if let stream = streamsById[streamId] {
            let ownEpg = (stream.epgChannelId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !ownEpg.isEmpty {
                return streamId
            }
            let norm = TVEPGNameNormalizer.normalize(stream.name)
            if !norm.isEmpty, let sibling = epgEnabledByNormalizedName[norm]?.first {
                return sibling.streamId
            }
        }
        return streamId
    }

    func manualSourceStream(for streamId: Int) -> DBLiveStream? {
        guard let pid = activePlaylist?.id,
              let mappedId = TVEPGMappingStore.shared.mappedSource(playlistId: pid, for: streamId) else {
            return nil
        }
        return streamsById[mappedId]
    }

    func applyManualMapping(streamId: Int, sourceStreamId: Int) {
        guard let pid = activePlaylist?.id else { return }
        TVEPGMappingStore.shared.setMapping(playlistId: pid, streamId: streamId, sourceStreamId: sourceStreamId)
        snapshots.removeValue(forKey: streamId)
        requestIfNeeded(streamId: sourceStreamId, force: true)
    }

    func clearManualMapping(streamId: Int) {
        guard let pid = activePlaylist?.id else { return }
        TVEPGMappingStore.shared.clearMapping(playlistId: pid, streamId: streamId)
        snapshots.removeValue(forKey: streamId)
        requestIfNeeded(streamId: streamId, force: true)
    }

    func suggestedCandidates(for channelName: String, limit: Int = 12) -> [DBLiveStream] {
        let scored: [(DBLiveStream, Int)] = epgCandidateStreams.compactMap { cand in
            let s1 = TVEPGNameNormalizer.similarityScore(target: channelName, candidate: cand.name)
            let s2 = cand.epgChannelId.map {
                TVEPGNameNormalizer.similarityScore(target: channelName, candidate: $0)
            } ?? 0
            let best = max(s1, s2)
            return best >= 180 ? (cand, best) : nil
        }
        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    func snapshot(for streamId: Int) -> TVEPGSnapshot? {
        let sourceId = resolvedSourceStreamId(for: streamId)
        let snap = snapshots[sourceId] ?? snapshots[streamId]
        guard let snap else { return nil }
        let now = Date()
        if let current = snap.current, now > current.end {
            requestIfNeeded(streamId: streamId, force: true)
            if let rolledCurrent = snap.upcoming.first(where: { now >= $0.start && now <= $0.end }) {
                let remaining = snap.upcoming.filter { $0.start > rolledCurrent.start }
                return TVEPGSnapshot(current: rolledCurrent, upcoming: remaining, fetchedAt: snap.fetchedAt)
            }
        }
        return snap
    }

    func requestIfNeeded(streamId: Int, force: Bool = false) {
        guard let playlist = activePlaylist, playlist.kind == .xtream else { return }
        let fetchId = resolvedSourceStreamId(for: streamId)

        if !force, let existing = snapshots[fetchId] {
            let ttl = existing.isEmpty ? missTTL : hitTTL
            if Date().timeIntervalSince(existing.fetchedAt) < ttl {
                if let current = existing.current, Date() > current.end {
                    // Program rolled over — allow refresh.
                } else {
                    return
                }
            }
        }
        guard !inFlight.contains(fetchId) else { return }
        if !pendingQueue.contains(fetchId) {
            pendingQueue.append(fetchId)
            if pendingQueue.count > 40 {
                pendingQueue.removeFirst(pendingQueue.count - 40)
            }
        }
        drainQueue()
    }

    func prefetch(streamIds: [Int]) {
        for id in streamIds {
            requestIfNeeded(streamId: id)
        }
    }

    private func alternateSiblingStreamId(for streamId: Int) -> Int? {
        guard let stream = streamsById[streamId] else { return nil }
        let norm = TVEPGNameNormalizer.normalize(stream.name)
        guard !norm.isEmpty, let siblings = epgEnabledByNormalizedName[norm] else { return nil }
        let ownEpg = (stream.epgChannelId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return siblings.first { cand in
            cand.streamId != streamId &&
            (cand.epgChannelId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != ownEpg
        }?.streamId
    }

    private func drainQueue() {
        guard let playlist = activePlaylist, playlist.kind == .xtream else {
            pendingQueue.removeAll()
            return
        }
        while activeWorkers < maxConcurrentRequests, !pendingQueue.isEmpty {
            let streamId = pendingQueue.removeLast()
            guard !inFlight.contains(streamId) else { continue }
            inFlight.insert(streamId)
            activeWorkers += 1

            let targetPlaylistId = playlist.id
            let altSiblingId = alternateSiblingStreamId(for: streamId)
            let client = XtreamAPIClient(playlist: playlist, urlSession: epgSession)

            Task { [weak self] in
                var result = await Self.fetchSnapshot(client: client, streamId: streamId)
                // If primary stream had no short EPG, try one alternate EPG-enabled sibling automatically.
                if result.isEmpty, let altSiblingId {
                    let altResult = await Self.fetchSnapshot(client: client, streamId: altSiblingId)
                    if !altResult.isEmpty {
                        result = altResult
                    }
                }
                guard let self else { return }
                self.activeWorkers -= 1
                self.inFlight.remove(streamId)
                if self.activePlaylist?.id == targetPlaylistId {
                    self.snapshots[streamId] = result
                }
                self.drainQueue()
            }
        }
    }

    nonisolated private static func fetchSnapshot(client: XtreamAPIClient, streamId: Int) async -> TVEPGSnapshot {
        let now = Date()
        do {
            let listings = try await client.getShortEPG(streamId: streamId, limit: 12)
            let programs = listings.compactMap { parseProgram($0) }.sorted { $0.start < $1.start }
            let current = programs.first { $0.start <= now && $0.end > now }
                ?? programs.first { $0.end > now && $0.start.timeIntervalSince(now) < 300 }
            let upcoming: [TVEPGProgram]
            if let current {
                upcoming = programs.filter {
                    $0.start >= current.end.addingTimeInterval(-60) && $0.title != current.title
                }
            } else {
                upcoming = programs.filter { $0.start > now }
            }
            return TVEPGSnapshot(current: current, upcoming: upcoming, fetchedAt: now)
        } catch {
            return TVEPGSnapshot(current: nil, upcoming: [], fetchedAt: now)
        }
    }

    nonisolated private static func parseProgram(_ item: XtreamShortEPGListing) -> TVEPGProgram? {
        let title = item.decodedTitle
        guard !title.isEmpty else { return nil }
        guard let start = parseDate(timestamp: item.startTimestamp, string: item.start),
              let end = parseDate(timestamp: item.stopTimestamp, string: item.end),
              end > start else {
            return nil
        }
        return TVEPGProgram(title: title, description: item.decodedDescription, start: start, end: end)
    }

    nonisolated private static func parseDate(timestamp: Int?, string: String?) -> Date? {
        if let ts = timestamp, ts > 1_000_000_000 {
            return Date(timeIntervalSince1970: TimeInterval(ts))
        }
        guard let string, !string.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: string)
    }
}
