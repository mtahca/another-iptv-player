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

nonisolated struct TVEPGProgram: Equatable, Sendable {
    let title: String
    let description: String?
    let start: Date
    let end: Date

    func progress(at now: Date = Date()) -> Double {
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(start)
        return min(max(elapsed / total, 0), 1)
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
    let next: TVEPGProgram?
    let fetchedAt: Date

    var isEmpty: Bool { current == nil && next == nil }
}

/// Fast, non-blocking, rate-limited short-EPG cache for Apple TV.
/// Fetches `get_short_epg` lazily for visible/focused/playing channels without
/// ever blocking app startup or slowing down channel switching.
@MainActor
final class TVEPGService: ObservableObject {
    static let shared = TVEPGService()

    @Published private(set) var snapshots: [Int: TVEPGSnapshot] = [:]

    private var activePlaylist: Playlist?
    private var inFlight: Set<Int> = []
    private var pendingQueue: [Int] = []
    private var activeWorkers = 0
    private let maxConcurrentRequests = 4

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
    }

    func snapshot(for streamId: Int) -> TVEPGSnapshot? {
        guard let snap = snapshots[streamId] else { return nil }
        let now = Date()
        if let current = snap.current, now > current.end {
            // Current program ended; promote next if it's now active and refresh in background.
            requestIfNeeded(streamId: streamId, force: true)
            if let next = snap.next, now >= next.start && now <= next.end {
                return TVEPGSnapshot(current: next, next: nil, fetchedAt: snap.fetchedAt)
            }
        }
        return snap
    }

    func requestIfNeeded(streamId: Int, force: Bool = false) {
        guard let playlist = activePlaylist, playlist.kind == .xtream else { return }
        if !force, let existing = snapshots[streamId] {
            let ttl = existing.isEmpty ? missTTL : hitTTL
            if Date().timeIntervalSince(existing.fetchedAt) < ttl {
                if let current = existing.current, Date() > current.end {
                    // Program rolled over — allow refresh.
                } else {
                    return
                }
            }
        }
        guard !inFlight.contains(streamId) else { return }
        if !pendingQueue.contains(streamId) {
            pendingQueue.append(streamId)
            // Keep queue bounded so rapid scrolling never creates a stale backlog.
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

    private func drainQueue() {
        guard let playlist = activePlaylist, playlist.kind == .xtream else {
            pendingQueue.removeAll()
            return
        }
        while activeWorkers < maxConcurrentRequests, !pendingQueue.isEmpty {
            // LIFO: prioritize the most recently visible/focused channel for instant UI feel.
            let streamId = pendingQueue.removeLast()
            guard !inFlight.contains(streamId) else { continue }
            inFlight.insert(streamId)
            activeWorkers += 1

            let targetPlaylistId = playlist.id
            let client = XtreamAPIClient(playlist: playlist, urlSession: epgSession)

            Task { [weak self] in
                let result = await Self.fetchSnapshot(client: client, streamId: streamId)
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
            let listings = try await client.getShortEPG(streamId: streamId, limit: 4)
            let programs = listings.compactMap { parseProgram($0) }.sorted { $0.start < $1.start }
            let current = programs.first { $0.start <= now && $0.end > now }
                ?? programs.first { $0.end > now && $0.start.timeIntervalSince(now) < 300 }
            let next: TVEPGProgram?
            if let current {
                next = programs.first { $0.start >= current.end.addingTimeInterval(-60) && $0.title != current.title }
            } else {
                next = programs.first { $0.start > now }
            }
            return TVEPGSnapshot(current: current, next: next, fetchedAt: now)
        } catch {
            return TVEPGSnapshot(current: nil, next: nil, fetchedAt: now)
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
