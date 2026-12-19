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

enum TVEPGSourcePriority: String, CaseIterable, Identifiable {
    case customXMLTVFirst = "custom_first"
    case xtreamFirst = "xtream_first"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .customXMLTVFirst: return L("tv.epg.settings.priority_custom")
        case .xtreamFirst:      return L("tv.epg.settings.priority_xtream")
        }
    }
}

nonisolated enum TVEPGManualTarget: Equatable, Hashable, Sendable {
    case xmltv(channelId: String)
    case xtream(streamId: Int)

    var serialized: String {
        switch self {
        case .xmltv(let id): return "xmltv:\(id)"
        case .xtream(let sid): return "xtream:\(sid)"
        }
    }

    init?(serialized: String) {
        if serialized.hasPrefix("xmltv:") {
            let id = String(serialized.dropFirst("xmltv:".count))
            guard !id.isEmpty else { return nil }
            self = .xmltv(channelId: id)
        } else if serialized.hasPrefix("xtream:"), let sid = Int(serialized.dropFirst("xtream:".count)) {
            self = .xtream(streamId: sid)
        } else if let sid = Int(serialized) {
            self = .xtream(streamId: sid)
        } else {
            return nil
        }
    }
}

/// Persistent per-playlist manual EPG channel overrides (`targetStreamId -> xmltv or xtream source`).
@MainActor
final class TVEPGMappingStore: ObservableObject {
    static let shared = TVEPGMappingStore()

    @Published private(set) var version: Int = 0
    private let defaults = UserDefaults.standard

    private func storageKey(for playlistId: UUID) -> String {
        "tv_epg_channel_mappings_v2.\(playlistId.uuidString)"
    }

    private func legacyStorageKey(for playlistId: UUID) -> String {
        "tv_epg_channel_mappings.\(playlistId.uuidString)"
    }

    func mappedTarget(playlistId: UUID, for streamId: Int) -> TVEPGManualTarget? {
        if let dict = defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: String],
           let raw = dict[String(streamId)],
           let target = TVEPGManualTarget(serialized: raw) {
            return target
        }
        if let legacy = defaults.dictionary(forKey: legacyStorageKey(for: playlistId)) as? [String: Int],
           let sid = legacy[String(streamId)] {
            return .xtream(streamId: sid)
        }
        return nil
    }

    func setMapping(playlistId: UUID, streamId: Int, target: TVEPGManualTarget) {
        var dict = (defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: String]) ?? [:]
        dict[String(streamId)] = target.serialized
        defaults.set(dict, forKey: storageKey(for: playlistId))
        version &+= 1
    }

    func clearMapping(playlistId: UUID, streamId: Int) {
        var changed = false
        var dict = (defaults.dictionary(forKey: storageKey(for: playlistId)) as? [String: String]) ?? [:]
        if dict.removeValue(forKey: String(streamId)) != nil {
            defaults.set(dict, forKey: storageKey(for: playlistId))
            changed = true
        }
        var legacy = (defaults.dictionary(forKey: legacyStorageKey(for: playlistId)) as? [String: Int]) ?? [:]
        if legacy.removeValue(forKey: String(streamId)) != nil {
            defaults.set(legacy, forKey: legacyStorageKey(for: playlistId))
            changed = true
        }
        if changed { version &+= 1 }
    }

    func removeAll(playlistId: UUID) {
        var changed = false
        for key in [storageKey(for: playlistId), legacyStorageKey(for: playlistId)] {
            if defaults.object(forKey: key) != nil {
                defaults.removeObject(forKey: key)
                changed = true
            }
        }
        if changed { version &+= 1 }
    }
}

/// Normalizes IPTV channel names so variants like "TR: BEIN SPORTS 1 4K RAW",
/// "beIN Sports 1 HD", and "BeinSports1.tr" match cleanly.
nonisolated enum TVEPGNameNormalizer {
    private static let noiseTokens: Set<String> = [
        "tr", "tur", "turkey", "uk", "us", "usa", "en", "de", "fr", "es", "it", "nl", "ar", "eu",
        "4k", "uhd", "fhd", "hd", "sd", "hevc", "h265", "h264", "raw", "vip", "ultra",
        "50fps", "60fps", "25fps", "backup", "yedek", "alt", "new", "yeni", "low", "high",
        "hq", "lq", "fullhd", "1080p", "720p", "2160p", "hdr", "dolby", "atmos", "tv", "com", "net",
    ]

    static func normalize(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "tr_TR"))
            .lowercased()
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

    /// Compact alphanumeric key without spaces (e.g. "TR: TRT 1 4K" & "TRT1.tr" -> "trt1").
    static func compactKey(_ raw: String) -> String {
        normalize(raw).replacingOccurrences(of: " ", with: "")
    }

    static func similarityScore(target: String, candidate: String) -> Int {
        let a = normalize(target)
        let b = normalize(candidate)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1000 }
        let ca = a.replacingOccurrences(of: " ", with: "")
        let cb = b.replacingOccurrences(of: " ", with: "")
        if ca == cb { return 960 }
        if cb.contains(ca) || ca.contains(cb) { return 720 - abs(ca.count - cb.count) * 4 }
        let aTokens = Set(a.split(separator: " ").map(String.init))
        let bTokens = Set(b.split(separator: " ").map(String.init))
        let overlap = aTokens.intersection(bTokens).count
        guard overlap > 0 else { return 0 }
        return overlap * 180 - abs(aTokens.count - bTokens.count) * 20
    }
}

// MARK: - Streaming Low-Memory XMLTV Parser (Plain XML + Gzip)

nonisolated struct TVXMLTVChannel: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let iconURL: URL?
}

nonisolated struct TVXMLTVParseResult: Sendable {
    let channels: [TVXMLTVChannel]
    let programsByChannelId: [String: [TVEPGProgram]]
    let totalPrograms: Int
}

nonisolated private enum TVGzipHelper {
    /// Decompresses RFC 1952 gzip data using Foundation's built-in raw zlib/deflate decoder.
    static func gunzipIfNeeded(_ data: Data) -> Data {
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            return data
        }
        let flags = data[3]
        var offset = 10

        // FEXTRA
        if (flags & 0x04) != 0 {
            guard offset + 2 <= data.count else { return data }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + xlen
        }
        // FNAME (zero-terminated)
        if (flags & 0x08) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FCOMMENT (zero-terminated)
        if (flags & 0x10) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        // FHCRC
        if (flags & 0x02) != 0 {
            offset += 2
        }
        guard offset < data.count - 8 else { return data }
        let deflatePayload = data.subdata(in: offset..<(data.count - 8))
        if let decompressed = try? (deflatePayload as NSData).decompressed(using: .zlib) as Data,
           !decompressed.isEmpty {
            return decompressed
        }
        return data
    }
}

nonisolated private final class TVXMLTVSAXParser: NSObject, XMLParserDelegate {
    private let windowStart: Date
    private let windowEnd: Date

    private var channels: [TVXMLTVChannel] = []
    private var programsByChannelId: [String: [TVEPGProgram]] = [:]
    private var totalPrograms = 0

    // Current element state
    private var inChannel = false
    private var currentChannelId = ""
    private var currentChannelName = ""
    private var currentChannelIcon: String?

    private var inProgramme = false
    private var progChannelId = ""
    private var progStart: Date?
    private var progStop: Date?
    private var progTitle = ""
    private var progDesc = ""

    private var activeTag = ""
    private var textBuffer = ""

    init(now: Date = Date()) {
        self.windowStart = now.addingTimeInterval(-600)          // 10 min ago
        self.windowEnd = now.addingTimeInterval(36 * 3600)       // +36 hours
    }

    static func parse(data: Data) -> TVXMLTVParseResult {
        let xmlData = TVGzipHelper.gunzipIfNeeded(data)
        let delegate = TVXMLTVSAXParser()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()

        // Sort each channel's programs chronologically
        var sortedMap: [String: [TVEPGProgram]] = [:]
        sortedMap.reserveCapacity(delegate.programsByChannelId.count)
        for (cid, list) in delegate.programsByChannelId {
            sortedMap[cid] = list.sorted { $0.start < $1.start }
        }
        return TVXMLTVParseResult(
            channels: delegate.channels,
            programsByChannelId: sortedMap,
            totalPrograms: delegate.totalPrograms
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        activeTag = elementName
        textBuffer.removeAll(keepingCapacity: true)

        if elementName == "channel" {
            inChannel = true
            currentChannelId = (attributeDict["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            currentChannelName = ""
            currentChannelIcon = nil
        } else if inChannel && elementName == "icon" {
            if let src = attributeDict["src"], !src.isEmpty {
                currentChannelIcon = src
            }
        } else if elementName == "programme" {
            let cid = (attributeDict["channel"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cid.isEmpty,
                  let sRaw = attributeDict["start"],
                  let eRaw = attributeDict["stop"],
                  let start = Self.parseXMLTVDate(sRaw),
                  let stop = Self.parseXMLTVDate(eRaw),
                  stop > start,
                  stop >= windowStart,
                  start <= windowEnd else {
                inProgramme = false
                return
            }
            inProgramme = true
            progChannelId = cid
            progStart = start
            progStop = stop
            progTitle = ""
            progDesc = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inChannel && activeTag == "display-name" {
            textBuffer.append(string)
        } else if inProgramme && (activeTag == "title" || activeTag == "desc") {
            textBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if inChannel {
            if elementName == "display-name" && currentChannelName.isEmpty {
                currentChannelName = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if elementName == "channel" {
                if !currentChannelId.isEmpty {
                    let display = currentChannelName.isEmpty ? currentChannelId : currentChannelName
                    channels.append(TVXMLTVChannel(
                        id: currentChannelId,
                        displayName: display,
                        iconURL: currentChannelIcon.flatMap(URL.init(string:))
                    ))
                }
                inChannel = false
            }
        } else if inProgramme {
            if elementName == "title" && progTitle.isEmpty {
                progTitle = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if elementName == "desc" && progDesc.isEmpty {
                progDesc = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if elementName == "programme" {
                if !progTitle.isEmpty, let start = progStart, let stop = progStop {
                    let key = progChannelId.lowercased()
                    let program = TVEPGProgram(
                        title: progTitle,
                        description: progDesc.isEmpty ? nil : progDesc,
                        start: start,
                        end: stop
                    )
                    programsByChannelId[key, default: []].append(program)
                    totalPrograms += 1
                }
                inProgramme = false
            }
        }
        activeTag = ""
        textBuffer.removeAll(keepingCapacity: true)
    }

    /// Fast manual XMLTV timestamp parser (`YYYYMMDDHHmmss +0300` / `YYYYMMDDHHmmss` / `YYYYMMDDHHmm`).
    private static func parseXMLTVDate(_ raw: String) -> Date? {
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard bytes.count >= 12 else { return nil }

        func digit(_ idx: Int) -> Int? {
            guard idx < bytes.count else { return nil }
            let b = bytes[idx]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        func num(_ start: Int, _ len: Int) -> Int? {
            var val = 0
            for i in start..<(start + len) {
                guard let d = digit(i) else { return nil }
                val = val * 10 + d
            }
            return val
        }

        guard let year = num(0, 4),
              let month = num(4, 2),
              let day = num(6, 2),
              let hour = num(8, 2),
              let minute = num(10, 2) else { return nil }
        let second = (bytes.count >= 14 ? num(12, 2) : 0) ?? 0

        var tzOffsetSeconds = 0
        var idx = bytes.count >= 14 ? 14 : 12
        while idx < bytes.count && bytes[idx] == 32 { idx += 1 } // skip spaces
        if idx < bytes.count {
            let signByte = bytes[idx]
            if signByte == 43 || signByte == 45 { // '+' or '-'
                let sign = (signByte == 43) ? 1 : -1
                if let tzH = num(idx + 1, 2), let tzM = num(idx + 3, 2) {
                    tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
                }
            }
        }

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: tzOffsetSeconds)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }
}

// MARK: - Unified Manual EPG Match Candidate (Custom XMLTV + Xtream)

struct TVEPGMatchCandidate: Identifiable, Hashable {
    enum SourceKind: String, Hashable {
        case xmltv
        case xtream
    }

    let id: String
    let target: TVEPGManualTarget
    let source: SourceKind
    let displayName: String
    let epgId: String
    let logoURL: URL?
    let xmltvProgramCount: Int?
}

/// Fast, non-blocking, rate-limited EPG engine for Apple TV.
/// Supports:
/// - Custom XMLTV URLs (plain XML & `.gz`) with disk cache and 36h windowed SAX parsing
/// - User-selectable source priority (Custom XMLTV First vs Xtream EPG First)
/// - Automatic sibling & normalized-name matching (`TR: TRT 1 4K` -> `TRT1.tr` / `TRT 1 HD`)
/// - Persistent manual EPG channel matching across both Custom XMLTV and Xtream channels
@MainActor
final class TVEPGService: ObservableObject {
    static let shared = TVEPGService()

    @Published private(set) var snapshots: [Int: TVEPGSnapshot] = [:]
    @Published private(set) var xmltvVersion: Int = 0
    @Published var customXMLTVURL: String = ""
    @Published var sourcePriority: TVEPGSourcePriority = .customXMLTVFirst
    @Published private(set) var isLoadingXMLTV: Bool = false
    @Published private(set) var xmltvChannelCount: Int = 0
    @Published private(set) var xmltvProgramCount: Int = 0
    @Published private(set) var xmltvLastUpdated: Date?
    @Published private(set) var xmltvError: String?

    private(set) var activePlaylist: Playlist?
    private var inFlight: Set<Int> = []
    private var pendingQueue: [Int] = []
    private var activeWorkers = 0
    private let maxConcurrentRequests = 4

    // Xtream catalog indices
    private var streamsById: [Int: DBLiveStream] = [:]
    private var epgEnabledByNormalizedName: [String: [DBLiveStream]] = [:]
    private(set) var epgCandidateStreams: [DBLiveStream] = []

    // Custom XMLTV indices
    private var xmltvChannels: [TVXMLTVChannel] = []
    private var xmltvChannelsByLowerId: [String: TVXMLTVChannel] = [:]
    private var xmltvProgramsByLowerId: [String: [TVEPGProgram]] = [:]
    private var xmltvIdByNormName: [String: String] = [:]
    private var xmltvIdByCompactKey: [String: String] = [:]
    private var xmltvLoadTask: Task<Void, Never>?

    private let hitTTL: TimeInterval = 600   // 10 min
    private let missTTL: TimeInterval = 180  // 3 min
    private let xmltvRefreshInterval: TimeInterval = 6 * 3600 // 6 hours

    private let customURLKey = "tv_custom_xmltv_url"
    private let priorityKey = "tv_epg_source_priority"
    private let xmltvUpdatedAtKey = "tv_custom_xmltv_updated_at"

    private let epgSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    private let xmltvSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    private init() {
        let defaults = UserDefaults.standard
        customXMLTVURL = defaults.string(forKey: customURLKey) ?? ""
        if let raw = defaults.string(forKey: priorityKey),
           let parsed = TVEPGSourcePriority(rawValue: raw) {
            sourcePriority = parsed
        }
        if let ts = defaults.object(forKey: xmltvUpdatedAtKey) as? Double, ts > 0 {
            xmltvLastUpdated = Date(timeIntervalSince1970: ts)
        }
    }

    var hasCustomXMLTVConfigured: Bool {
        !customXMLTVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var xmltvCacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("odin_custom_xmltv_cache.dat")
    }

    func configure(playlist: Playlist) {
        if activePlaylist?.id != playlist.id {
            activePlaylist = playlist
            snapshots.removeAll()
            inFlight.removeAll()
            pendingQueue.removeAll()
            streamsById.removeAll()
            epgEnabledByNormalizedName.removeAll()
            epgCandidateStreams.removeAll()
        }
        loadCustomXMLTVIfConfigured(forceRefresh: false)
    }

    func saveCustomXMLTVURL(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        customXMLTVURL = trimmed
        UserDefaults.standard.set(trimmed, forKey: customURLKey)
        xmltvError = nil
        if trimmed.isEmpty {
            clearXMLTVInMemoryAndDisk()
        } else {
            loadCustomXMLTVIfConfigured(forceRefresh: true)
        }
    }

    func clearCustomXMLTVURL() {
        customXMLTVURL = ""
        UserDefaults.standard.removeObject(forKey: customURLKey)
        clearXMLTVInMemoryAndDisk()
    }

    func setSourcePriority(_ priority: TVEPGSourcePriority) {
        sourcePriority = priority
        UserDefaults.standard.set(priority.rawValue, forKey: priorityKey)
        xmltvVersion &+= 1
    }

    private func clearXMLTVInMemoryAndDisk() {
        xmltvLoadTask?.cancel()
        isLoadingXMLTV = false
        xmltvChannels = []
        xmltvChannelsByLowerId = [:]
        xmltvProgramsByLowerId = [:]
        xmltvIdByNormName = [:]
        xmltvIdByCompactKey = [:]
        xmltvChannelCount = 0
        xmltvProgramCount = 0
        xmltvLastUpdated = nil
        xmltvError = nil
        UserDefaults.standard.removeObject(forKey: xmltvUpdatedAtKey)
        try? FileManager.default.removeItem(at: xmltvCacheURL)
        xmltvVersion &+= 1
    }

    func loadCustomXMLTVIfConfigured(forceRefresh: Bool = false) {
        let trimmed = customXMLTVURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = URL(string: trimmed) else {
            xmltvError = L("misc.xtream.invalid_url", trimmed)
            return
        }
        if !forceRefresh && xmltvProgramCount > 0 {
            if let last = xmltvLastUpdated, Date().timeIntervalSince(last) < xmltvRefreshInterval {
                return
            }
        }

        xmltvLoadTask?.cancel()
        isLoadingXMLTV = true
        xmltvError = nil

        let cacheURL = xmltvCacheURL
        let lastUpdated = xmltvLastUpdated
        let refreshInterval = xmltvRefreshInterval
        let session = xmltvSession

        xmltvLoadTask = Task { [weak self] in
            // Fast path: hydrate immediately from disk cache if present and not forcing network refresh.
            if !forceRefresh,
               FileManager.default.fileExists(atPath: cacheURL.path),
               let cachedData = try? Data(contentsOf: cacheURL),
               !cachedData.isEmpty {
                let parsed = await Task.detached(priority: .utility) {
                    TVXMLTVSAXParser.parse(data: cachedData)
                }.value
                guard !Task.isCancelled, let self else { return }
                if parsed.totalPrograms > 0 || !parsed.channels.isEmpty {
                    self.applyXMLTVResult(parsed, updatedAt: lastUpdated ?? Date())
                    // If cache is still fresh, we're done!
                    if let last = lastUpdated, Date().timeIntervalSince(last) < refreshInterval {
                        self.isLoadingXMLTV = false
                        return
                    }
                }
            }

            // Network download
            do {
                var req = URLRequest(url: url)
                req.setValue("OdinStream/2.0 (AppleTV)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: req)
                guard !Task.isCancelled else { return }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    await MainActor.run {
                        self?.isLoadingXMLTV = false
                        self?.xmltvError = "HTTP \(http.statusCode)"
                    }
                    return
                }
                guard !data.isEmpty else {
                    await MainActor.run {
                        self?.isLoadingXMLTV = false
                        self?.xmltvError = L("tv.epg.no_data_badge")
                    }
                    return
                }

                try? data.write(to: cacheURL, options: .atomic)
                let parsed = await Task.detached(priority: .utility) {
                    TVXMLTVSAXParser.parse(data: data)
                }.value
                guard !Task.isCancelled, let self else { return }

                let now = Date()
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: self.xmltvUpdatedAtKey)
                self.applyXMLTVResult(parsed, updatedAt: now)
                self.isLoadingXMLTV = false
                if parsed.channels.isEmpty && parsed.totalPrograms == 0 {
                    self.xmltvError = L("tv.epg.match_none_found")
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isLoadingXMLTV = false
                self.xmltvError = error.localizedDescription
            }
        }
    }

    private func applyXMLTVResult(_ parsed: TVXMLTVParseResult, updatedAt: Date) {
        var byLowerId: [String: TVXMLTVChannel] = [:]
        byLowerId.reserveCapacity(parsed.channels.count)
        var byNorm: [String: String] = [:]
        var byCompact: [String: String] = [:]

        // Prefer channels that actually have programs when resolving name collisions.
        let ordered = parsed.channels.sorted { lhs, rhs in
            let lc = parsed.programsByChannelId[lhs.id.lowercased()]?.count ?? 0
            let rc = parsed.programsByChannelId[rhs.id.lowercased()]?.count ?? 0
            return lc > rc
        }

        for ch in ordered {
            let lid = ch.id.lowercased()
            byLowerId[lid] = ch
            for candidateStr in [ch.displayName, ch.id] {
                let norm = TVEPGNameNormalizer.normalize(candidateStr)
                if !norm.isEmpty, byNorm[norm] == nil {
                    byNorm[norm] = lid
                }
                let compact = TVEPGNameNormalizer.compactKey(candidateStr)
                if !compact.isEmpty, byCompact[compact] == nil {
                    byCompact[compact] = lid
                }
            }
        }

        // Also index program-only channel IDs (some XMLTV feeds omit <channel> tags)
        var allChannels = ordered
        for (lid, progs) in parsed.programsByChannelId where byLowerId[lid] == nil && !progs.isEmpty {
            let synthetic = TVXMLTVChannel(id: lid, displayName: lid, iconURL: nil)
            byLowerId[lid] = synthetic
            allChannels.append(synthetic)
            let norm = TVEPGNameNormalizer.normalize(lid)
            if !norm.isEmpty, byNorm[norm] == nil { byNorm[norm] = lid }
            let compact = TVEPGNameNormalizer.compactKey(lid)
            if !compact.isEmpty, byCompact[compact] == nil { byCompact[compact] = lid }
        }

        xmltvChannels = allChannels
        xmltvChannelsByLowerId = byLowerId
        xmltvProgramsByLowerId = parsed.programsByChannelId
        xmltvIdByNormName = byNorm
        xmltvIdByCompactKey = byCompact
        xmltvChannelCount = allChannels.count
        xmltvProgramCount = parsed.totalPrograms
        xmltvLastUpdated = updatedAt
        xmltvError = nil
        xmltvVersion &+= 1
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

    // MARK: - XMLTV Resolution & Snapshots

    private func resolveXMLTVChannelLowerId(for streamId: Int) -> String? {
        guard !xmltvProgramsByLowerId.isEmpty else { return nil }
        if let pid = activePlaylist?.id,
           case .xmltv(let manualCid) = TVEPGMappingStore.shared.mappedTarget(playlistId: pid, for: streamId) {
            return manualCid.lowercased()
        }
        guard let stream = streamsById[streamId] else { return nil }

        // 1. Exact epgChannelId match
        if let rawEpg = stream.epgChannelId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawEpg.isEmpty {
            let lid = rawEpg.lowercased()
            if xmltvProgramsByLowerId[lid] != nil { return lid }
            let norm = TVEPGNameNormalizer.normalize(rawEpg)
            if !norm.isEmpty, let matched = xmltvIdByNormName[norm] { return matched }
            let compact = TVEPGNameNormalizer.compactKey(rawEpg)
            if !compact.isEmpty, let matched = xmltvIdByCompactKey[compact] { return matched }
        }

        // 2. Normalized channel name match (e.g. "TR: TRT 1 4K RAW" -> "trt 1" / "trt1")
        let normName = TVEPGNameNormalizer.normalize(stream.name)
        if !normName.isEmpty, let matched = xmltvIdByNormName[normName] {
            return matched
        }
        let compactName = TVEPGNameNormalizer.compactKey(stream.name)
        if !compactName.isEmpty, let matched = xmltvIdByCompactKey[compactName] {
            return matched
        }
        return nil
    }

    func xmltvSnapshot(forLowerId lowerId: String) -> TVEPGSnapshot? {
        guard let programs = xmltvProgramsByLowerId[lowerId], !programs.isEmpty else { return nil }
        let now = Date()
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
        if current == nil && upcoming.isEmpty { return nil }
        return TVEPGSnapshot(current: current, upcoming: Array(upcoming.prefix(24)), fetchedAt: now)
    }

    private func xmltvSnapshot(for streamId: Int) -> TVEPGSnapshot? {
        guard let lowerId = resolveXMLTVChannelLowerId(for: streamId) else { return nil }
        return xmltvSnapshot(forLowerId: lowerId)
    }

    // MARK: - Xtream Resolution & Unified Manual Mapping

    func resolvedXtreamSourceStreamId(for streamId: Int) -> Int {
        if let pid = activePlaylist?.id,
           case .xtream(let manualSid) = TVEPGMappingStore.shared.mappedTarget(playlistId: pid, for: streamId) {
            return manualSid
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

    func manualMappingTarget(for streamId: Int) -> TVEPGManualTarget? {
        guard let pid = activePlaylist?.id else { return nil }
        return TVEPGMappingStore.shared.mappedTarget(playlistId: pid, for: streamId)
    }

    func manualMappingDisplayName(for streamId: Int) -> String? {
        guard let target = manualMappingTarget(for: streamId) else { return nil }
        switch target {
        case .xmltv(let cid):
            return xmltvChannelsByLowerId[cid.lowercased()]?.displayName ?? cid
        case .xtream(let sid):
            return streamsById[sid]?.name ?? "Stream #\(sid)"
        }
    }

    func applyManualMapping(streamId: Int, target: TVEPGManualTarget) {
        guard let pid = activePlaylist?.id else { return }
        TVEPGMappingStore.shared.setMapping(playlistId: pid, streamId: streamId, target: target)
        snapshots.removeValue(forKey: streamId)
        if case .xtream(let sourceSid) = target {
            requestXtreamShortEPG(streamId: sourceSid, force: true)
        }
        xmltvVersion &+= 1
    }

    func clearManualMapping(streamId: Int) {
        guard let pid = activePlaylist?.id else { return }
        TVEPGMappingStore.shared.clearMapping(playlistId: pid, streamId: streamId)
        snapshots.removeValue(forKey: streamId)
        requestIfNeeded(streamId: streamId, force: true)
        xmltvVersion &+= 1
    }

    var allMatchCandidates: [TVEPGMatchCandidate] {
        var list: [TVEPGMatchCandidate] = []
        list.reserveCapacity(xmltvChannels.count + epgCandidateStreams.count)

        let xmltvItems: [TVEPGMatchCandidate] = xmltvChannels.map { ch in
            let count = xmltvProgramsByLowerId[ch.id.lowercased()]?.count ?? 0
            return TVEPGMatchCandidate(
                id: "xmltv:\(ch.id)",
                target: .xmltv(channelId: ch.id),
                source: .xmltv,
                displayName: ch.displayName,
                epgId: ch.id,
                logoURL: ch.iconURL,
                xmltvProgramCount: count
            )
        }
        let xtreamItems: [TVEPGMatchCandidate] = epgCandidateStreams.map { s in
            TVEPGMatchCandidate(
                id: "xtream:\(s.streamId)",
                target: .xtream(streamId: s.streamId),
                source: .xtream,
                displayName: s.name,
                epgId: s.epgChannelId ?? "",
                logoURL: s.streamIcon.flatMap(URL.init(string:)),
                xmltvProgramCount: nil
            )
        }

        if sourcePriority == .customXMLTVFirst {
            list.append(contentsOf: xmltvItems)
            list.append(contentsOf: xtreamItems)
        } else {
            list.append(contentsOf: xtreamItems)
            list.append(contentsOf: xmltvItems)
        }
        return list
    }

    func suggestedMatchCandidates(for channelName: String, limit: Int = 14) -> [TVEPGMatchCandidate] {
        let scored: [(TVEPGMatchCandidate, Int)] = allMatchCandidates.compactMap { cand in
            let s1 = TVEPGNameNormalizer.similarityScore(target: channelName, candidate: cand.displayName)
            let s2 = cand.epgId.isEmpty ? 0 : TVEPGNameNormalizer.similarityScore(target: channelName, candidate: cand.epgId)
            var best = max(s1, s2)
            guard best >= 180 else { return nil }
            // Boost candidates confirmed to carry live XMLTV program data
            if let cnt = cand.xmltvProgramCount {
                best += cnt > 0 ? 120 : -150
            }
            if sourcePriority == .customXMLTVFirst && cand.source == .xmltv {
                best += 60
            }
            return (cand, best)
        }
        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    func previewSnapshot(for candidate: TVEPGMatchCandidate) -> TVEPGSnapshot? {
        switch candidate.target {
        case .xmltv(let cid):
            return xmltvSnapshot(forLowerId: cid.lowercased())
        case .xtream(let sid):
            return snapshots[sid]
        }
    }

    func requestPreviewIfNeeded(for candidate: TVEPGMatchCandidate) {
        if case .xtream(let sid) = candidate.target {
            requestXtreamShortEPG(streamId: sid, force: false)
        }
    }

    // MARK: - Priority-Aware Snapshot Lookup

    func snapshot(for streamId: Int) -> TVEPGSnapshot? {
        let _ = xmltvVersion

        // 1. Respect explicit manual mapping first regardless of source priority!
        if let manual = manualMappingTarget(for: streamId) {
            switch manual {
            case .xmltv(let cid):
                return xmltvSnapshot(forLowerId: cid.lowercased())
            case .xtream(let sid):
                return xtreamSnapshot(forSourceId: sid, targetStreamId: streamId)
            }
        }

        // 2. Otherwise follow user-chosen priority with automatic fallback
        switch sourcePriority {
        case .customXMLTVFirst:
            if let xmlSnap = xmltvSnapshot(for: streamId), !xmlSnap.isEmpty {
                return xmlSnap
            }
            return xtreamSnapshot(forSourceId: resolvedXtreamSourceStreamId(for: streamId), targetStreamId: streamId)

        case .xtreamFirst:
            if let xtSnap = xtreamSnapshot(forSourceId: resolvedXtreamSourceStreamId(for: streamId), targetStreamId: streamId),
               !xtSnap.isEmpty {
                return xtSnap
            }
            return xmltvSnapshot(for: streamId)
        }
    }

    private func xtreamSnapshot(forSourceId sourceId: Int, targetStreamId: Int) -> TVEPGSnapshot? {
        let snap = snapshots[sourceId] ?? snapshots[targetStreamId]
        guard let snap else { return nil }
        let now = Date()
        if let current = snap.current, now > current.end {
            requestXtreamShortEPG(streamId: sourceId, force: true)
            if let rolledCurrent = snap.upcoming.first(where: { now >= $0.start && now <= $0.end }) {
                let remaining = snap.upcoming.filter { $0.start > rolledCurrent.start }
                return TVEPGSnapshot(current: rolledCurrent, upcoming: remaining, fetchedAt: snap.fetchedAt)
            }
        }
        return snap
    }

    func requestIfNeeded(streamId: Int, force: Bool = false) {
        // If explicitly mapped to XMLTV, no Xtream request needed.
        if let manual = manualMappingTarget(for: streamId) {
            switch manual {
            case .xmltv:
                return
            case .xtream(let sid):
                requestXtreamShortEPG(streamId: sid, force: force)
                return
            }
        }
        // If custom XMLTV is preferred and already has live data for this channel, skip Xtream network fetch!
        if sourcePriority == .customXMLTVFirst, let xmlSnap = xmltvSnapshot(for: streamId), !xmlSnap.isEmpty {
            return
        }
        let fetchId = resolvedXtreamSourceStreamId(for: streamId)
        requestXtreamShortEPG(streamId: fetchId, force: force)
    }

    private func requestXtreamShortEPG(streamId fetchId: Int, force: Bool) {
        guard let playlist = activePlaylist, playlist.kind == .xtream else { return }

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
