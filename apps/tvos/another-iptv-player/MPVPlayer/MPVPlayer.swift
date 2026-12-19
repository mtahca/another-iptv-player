import Combine
import Foundation
import Libmpv
import QuartzCore
import UIKit

public nonisolated struct MPVTrack: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case video, audio, sub
    }

    public let id: Int64
    public let kind: Kind
    public let title: String?
    public let lang: String?
    public let codec: String?

    public var displayName: String {
        let base: String
        if let title, !title.isEmpty { base = title }
        else if let lang, !lang.isEmpty { base = lang.uppercased() }
        else { base = "Track \(id)" }
        if let codec, !codec.isEmpty, title == nil || title?.isEmpty == true {
            return "\(base) · \(codec)"
        }
        return base
    }
}

public nonisolated struct MPVPlaybackError: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// Server returned 404/403/5xx, timed out, closed with empty stream, or sent invalid stream data.
        case streamSource
        /// Local video/audio decoder or output pipeline failed.
        case player
    }

    public let origin: Origin
    public let titleKey: String
    public let detailKey: String
    public let technicalDetail: String
}

/// Main-actor observable wrapper consumed by SwiftUI views. All libmpv C state,
/// background queue work, and C callbacks live in `nonisolated MPVCore` so
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` never triggers actor-executor
/// crashes on mpv's internal threads.
@MainActor
public final class MPVPlayer: ObservableObject {
    @Published public private(set) var isPaused = true
    @Published public private(set) var isConnecting = false
    @Published public private(set) var hasRenderedVideo = false
    @Published public private(set) var position: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var mediaTitle: String = ""
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var playbackError: MPVPlaybackError?
    @Published public private(set) var deliveredFPS: Double = 0
    @Published public private(set) var streamFPS: Double = 0
    @Published public private(set) var droppedFrameCount: Int64 = 0
    @Published public private(set) var delayedFrameCount: Int64 = 0
    @Published public private(set) var videoCodec: String = ""
    @Published public private(set) var hwdecCurrent: String = ""
    @Published public private(set) var videoWidth: Int = 0
    @Published public private(set) var videoHeight: Int = 0
    @Published public private(set) var isHDR: Bool = false
    @Published public private(set) var videoTracks: [MPVTrack] = []
    @Published public private(set) var audioTracks: [MPVTrack] = []
    @Published public private(set) var subtitleTracks: [MPVTrack] = []
    @Published public private(set) var selectedVideoTrackID: Int64 = 0
    @Published public private(set) var selectedAudioTrackID: Int64 = 0
    @Published public private(set) var selectedSubtitleTrackID: Int64 = 0

    private let core: MPVCore

    public init() {
        let core = MPVCore()
        self.core = core
        core.bind(owner: self)
    }

    deinit {
        core.dispose()
    }

    func attach(metalLayer: CAMetalLayer) {
        core.attach(metalLayer: metalLayer)
    }

    func detachSurface() {
        core.dispose()
    }

    public func load(_ url: URL, startAt seconds: TimeInterval = 0, isLive: Bool = false, muted: Bool = false) {
        errorMessage = nil
        playbackError = nil
        isConnecting = true
        hasRenderedVideo = false
        streamFPS = 0
        deliveredFPS = 0
        videoWidth = 0
        videoHeight = 0
        isHDR = false
        core.load(url, startAt: seconds, isLive: isLive, muted: muted)
    }

    public func stop() {
        isConnecting = false
        hasRenderedVideo = false
        errorMessage = nil
        playbackError = nil
        videoWidth = 0
        videoHeight = 0
        streamFPS = 0
        deliveredFPS = 0
        core.stop()
    }

    public func setMuted(_ muted: Bool) { core.setMuted(muted) }
    public func play() { core.setPaused(false) }
    public func pause() { core.setPaused(true) }
    public func togglePause() { core.togglePause() }
    public func seek(to seconds: TimeInterval) { core.seek(to: seconds) }
    public func seekRelative(_ offset: TimeInterval) { core.seekRelative(offset) }
    public func selectTrack(kind: MPVTrack.Kind, id: Int64) { core.selectTrack(kind: kind, id: id) }
    public func dispose() { core.dispose() }
    public func setVideoEnabled(_ enabled: Bool) { core.setVideoEnabled(enabled) }

    // MARK: - Main-actor property updates called from MPVCore

    fileprivate func applyPosition(_ v: TimeInterval) {
        position = v
        if v > 0 && isConnecting { isConnecting = false }
    }
    fileprivate func applyDuration(_ v: TimeInterval) { duration = v }
    fileprivate func applyPaused(_ v: Bool) { isPaused = v }
    fileprivate func applyMediaTitle(_ v: String) { mediaTitle = v }
    fileprivate func applyConnecting(_ v: Bool) {
        isConnecting = v
        if !v && playbackError == nil { hasRenderedVideo = true }
    }
    fileprivate func applyPlaybackError(_ err: MPVPlaybackError) {
        isConnecting = false
        hasRenderedVideo = false
        playbackError = err
        errorMessage = L(err.titleKey)
    }
    fileprivate func applyDeliveredFPS(_ v: Double) { deliveredFPS = v }
    fileprivate func applyStreamFPS(_ v: Double, fallbackOnly: Bool) {
        if !fallbackOnly || streamFPS == 0 {
            streamFPS = v
        }
    }
    fileprivate func applyDroppedFrames(_ v: Int64) { droppedFrameCount = v }
    fileprivate func applyDelayedFrames(_ v: Int64) { delayedFrameCount = v }
    fileprivate func applyVideoCodec(_ v: String) { videoCodec = v }
    fileprivate func applyHwdecCurrent(_ v: String) { hwdecCurrent = v }
    fileprivate func applyVideoWidth(_ v: Int) {
        videoWidth = v
        if v > 0 {
            if isConnecting { isConnecting = false }
            if !hasRenderedVideo { hasRenderedVideo = true }
        }
    }
    fileprivate func applyVideoHeight(_ v: Int) { videoHeight = v }
    fileprivate func applyIsHDR(_ v: Bool) { isHDR = v }
    fileprivate func applyTracks(video: [MPVTrack], audio: [MPVTrack], sub: [MPVTrack]) {
        videoTracks = video
        audioTracks = audio
        subtitleTracks = sub
    }
    fileprivate func applySelectedVideo(_ v: Int64) { selectedVideoTrackID = v }
    fileprivate func applySelectedAudio(_ v: Int64) { selectedAudioTrackID = v }
    fileprivate func applySelectedSubtitle(_ v: Int64) { selectedSubtitleTrackID = v }
}

// MARK: - Nonisolated libmpv (MPVKit / MoltenVK + AVFoundation) engine core

private final nonisolated class MPVCore: @unchecked Sendable {
    private static let wakeupCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { userdata in
        guard let userdata else { return }
        Unmanaged<MPVCore>.fromOpaque(userdata).takeUnretainedValue().drainEvents()
    }

    private let queue = DispatchQueue(label: "MPVPlayer.mpv", qos: .userInitiated)
    private let stateLock = NSLock()
    private var mpv: OpaquePointer?
    private var retained: Unmanaged<MPVCore>?
    private var isDisposed = false
    private var pendingLoad: (url: URL, startAt: TimeInterval, isLive: Bool, muted: Bool)?
    private weak var owner: MPVPlayer?

    private var lastPositionPublishAt: CFTimeInterval = 0
    private var recentErrorLogs: [String] = []
    private var currentLoadIsLive = false
    private var currentLoadMuted = false
    private var currentLoadStopped = true
    private var currentLoadRenderedMedia = false

    func bind(owner: MPVPlayer) {
        stateLock.lock()
        self.owner = owner
        stateLock.unlock()
    }

    func attach(metalLayer: CAMetalLayer) {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        guard !isDisposed, mpv == nil else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        bootstrap(metalLayer: metalLayer)

        stateLock.lock()
        let queued = pendingLoad
        pendingLoad = nil
        stateLock.unlock()

        if let queued {
            load(queued.url, startAt: queued.startAt, isLive: queued.isLive, muted: queued.muted)
        }
    }

    func load(_ url: URL, startAt seconds: TimeInterval, isLive: Bool, muted: Bool) {
        NSLog("MPVPlayer: loading %@ startAt=%f isLive=%d muted=%d", url.absoluteString, seconds, isLive ? 1 : 0, muted ? 1 : 0)
        stateLock.lock()
        if isDisposed {
            stateLock.unlock()
            return
        }
        if mpv == nil {
            pendingLoad = (url, seconds, isLive, muted)
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            self.recentErrorLogs.removeAll()
            self.currentLoadIsLive = isLive
            self.currentLoadMuted = muted
            self.currentLoadStopped = false
            self.currentLoadRenderedMedia = false

            // Fast startup tuning for Live TV vs full track probing for VOD movies/series
            if isLive {
                _ = mpv_set_property_string(handle, "demuxer-lavf-probesize", "1048576")
                _ = mpv_set_property_string(handle, "demuxer-lavf-analyzeduration", "1.2")
                _ = mpv_set_property_string(handle, "cache-pause-initial", "no")
                _ = mpv_set_property_string(handle, "cache-pause-wait", "0.5")
            } else {
                _ = mpv_set_property_string(handle, "demuxer-lavf-probesize", "5000000")
                _ = mpv_set_property_string(handle, "demuxer-lavf-analyzeduration", "5")
                _ = mpv_set_property_string(handle, "cache-pause-initial", "yes")
                _ = mpv_set_property_string(handle, "cache-pause-wait", "1")
            }

            var muteFlag: CInt = muted ? 1 : 0
            _ = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &muteFlag)

            // mpv 0.38+ loadfile syntax: loadfile <url> <flags> [<index> [<options>]]
            var tokens = ["loadfile", url.absoluteString, "replace"]
            if seconds > 1.0 {
                tokens.append("-1")
                tokens.append("start=\(seconds)")
            }
            let cStrings: [UnsafeMutablePointer<CChar>?] = tokens.map { strdup($0) }
            defer { cStrings.forEach { if let p = $0 { free(p) } } }
            var argv: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
            argv.append(nil)
            _ = mpv_command(handle, &argv)
            var flag: CInt = 0
            _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flag)
        }
    }

    func stop() {
        stateLock.lock()
        pendingLoad = nil
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            self.currentLoadStopped = true
            self.currentLoadRenderedMedia = false
            self.recentErrorLogs.removeAll()
            var muteFlag: CInt = 1
            _ = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &muteFlag)
            "stop".withCString { _ = mpv_command_string(handle, $0) }
        }
    }

    func setMuted(_ muted: Bool) {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            self.currentLoadMuted = muted
            var flag: CInt = muted ? 1 : 0
            _ = mpv_set_property(handle, "mute", MPV_FORMAT_FLAG, &flag)
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            var flag: CInt = paused ? 1 : 0
            _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flag)
        }
    }

    func togglePause() {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            var current: CInt = 0
            _ = mpv_get_property(handle, "pause", MPV_FORMAT_FLAG, &current)
            var flipped: CInt = current == 0 ? 1 : 0
            _ = mpv_set_property(handle, "pause", MPV_FORMAT_FLAG, &flipped)
        }
    }

    func seek(to seconds: TimeInterval) {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            let cmd = "seek \(seconds) absolute"
            cmd.withCString { _ = mpv_command_string(handle, $0) }
        }
    }

    func seekRelative(_ offset: TimeInterval) {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            let cmd = "seek \(offset) relative+exact"
            cmd.withCString { _ = mpv_command_string(handle, $0) }
        }
    }

    func selectTrack(kind: MPVTrack.Kind, id: Int64) {
        let propName: String
        switch kind {
        case .video: propName = "vid"
        case .audio: propName = "aid"
        case .sub:   propName = "sid"
        }
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            if id <= 0 {
                "no".withCString { val in
                    _ = mpv_set_property_string(handle, propName, val)
                }
            } else {
                let str = String(id)
                str.withCString { val in
                    _ = mpv_set_property_string(handle, propName, val)
                }
            }
        }
    }

    func setVideoEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            let value = enabled ? "auto" : "no"
            value.withCString { _ = mpv_set_property_string(handle, "vid", $0) }
        }
    }

    func dispose() {
        queue.async { [self] in
            self.destroyHandleSync()
        }
    }

    // MARK: - Private

    private func activeHandle() -> OpaquePointer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isDisposed else { return nil }
        return mpv
    }

    private func notifyOwner(_ update: @escaping @MainActor (MPVPlayer) -> Void) {
        stateLock.lock()
        let target = owner
        stateLock.unlock()
        guard let target else { return }
        DispatchQueue.main.async {
            update(target)
        }
    }

    private func bootstrap(metalLayer: CAMetalLayer) {
        guard let handle = mpv_create() else {
            postError("mpv_create failed")
            return
        }

        // Attach MetalLayer directly to libmpv's MoltenVK / gpu-next renderer for
        // native zero-copy 4K 60fps VideoToolbox hardware decoding on Apple TV.
        var layerPtr = Int64(bitPattern: UInt64(UInt(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque())))
        _ = mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPtr)
        _ = mpv_set_option_string(handle, "vo", "gpu-next")
        _ = mpv_set_option_string(handle, "gpu-api", "vulkan")
        _ = mpv_set_option_string(handle, "gpu-context", "moltenvk")
        // Prefer Apple's native AVFoundation (AVSampleBufferAudioRenderer) audio driver
        // on tvOS — avoids RemoteIO kAudioUnitErr_InvalidProperty (-10879) failures.
        _ = mpv_set_option_string(handle, "ao", "avfoundation,audiounit")

        #if targetEnvironment(simulator)
        _ = mpv_set_option_string(handle, "hwdec", "no")
        #else
        _ = mpv_set_option_string(handle, "hwdec", "videotoolbox")
        #endif

        _ = mpv_set_option_string(handle, "hwdec-codecs", "all")
        _ = mpv_set_option_string(handle, "video-rotate", "no")
        _ = mpv_set_option_string(handle, "keep-open", "yes")
        _ = mpv_set_option_string(handle, "idle", "yes")
        _ = mpv_set_option_string(handle, "audio-display", "no")
        _ = mpv_set_option_string(handle, "cache", "yes")
        _ = mpv_set_option_string(handle, "demuxer-max-bytes", "128MiB")
        _ = mpv_set_option_string(handle, "demuxer-max-back-bytes", "32MiB")
        _ = mpv_set_option_string(handle, "network-timeout", "14")
        _ = mpv_set_option_string(handle, "video-sync", "audio")
        _ = mpv_set_option_string(handle, "framedrop", "vo")
        _ = mpv_set_option_string(handle, "interpolation", "no")
        _ = mpv_set_option_string(handle, "vd-lavc-threads", "0")
        _ = mpv_set_option_string(handle, "subs-match-os-language", "yes")
        _ = mpv_set_option_string(handle, "subs-fallback", "yes")
        _ = mpv_set_option_string(handle, "osd-level", "0")
        _ = mpv_set_option_string(handle, "osd-on-seek", "no")
        _ = mpv_set_option_string(handle, "osc", "no")

        #if DEBUG
        _ = mpv_request_log_messages(handle, "v")
        #else
        _ = mpv_request_log_messages(handle, "warn")
        #endif

        let st = mpv_initialize(handle)
        if st < 0 {
            postError("mpv_initialize: \(String(cString: mpv_error_string(st)))")
            mpv_terminate_destroy(handle)
            return
        }

        let token = Unmanaged.passRetained(self)
        stateLock.lock()
        mpv = handle
        retained = token
        stateLock.unlock()

        mpv_set_wakeup_callback(handle, Self.wakeupCallback, token.toOpaque())
        observeProperties(handle: handle)
    }

    private func observeProperties(handle: OpaquePointer) {
        let props: [(UInt64, String, mpv_format)] = [
            (1, "time-pos", MPV_FORMAT_DOUBLE),
            (2, "duration", MPV_FORMAT_DOUBLE),
            (3, "pause", MPV_FORMAT_FLAG),
            (4, "media-title", MPV_FORMAT_STRING),
            (5, "estimated-vf-fps", MPV_FORMAT_DOUBLE),
            (6, "container-fps", MPV_FORMAT_DOUBLE),
            (7, "frame-drop-count", MPV_FORMAT_INT64),
            (8, "vo-delayed-frame-count", MPV_FORMAT_INT64),
            (9, "video-codec", MPV_FORMAT_STRING),
            (10, "hwdec-current", MPV_FORMAT_STRING),
            (11, "dwidth", MPV_FORMAT_INT64),
            (12, "dheight", MPV_FORMAT_INT64),
            (13, "track-list/count", MPV_FORMAT_INT64),
            (14, "vid", MPV_FORMAT_INT64),
            (15, "aid", MPV_FORMAT_INT64),
            (16, "sid", MPV_FORMAT_INT64),
            (17, "video-params/gamma", MPV_FORMAT_STRING),
            (18, "estimated-display-fps", MPV_FORMAT_DOUBLE),
        ]
        for (rid, name, fmt) in props {
            _ = mpv_observe_property(handle, rid, name, fmt)
        }
    }

    private func drainEvents() {
        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            while true {
                guard let evPtr = mpv_wait_event(handle, 0) else { break }
                let ev = evPtr.pointee
                if ev.event_id == MPV_EVENT_NONE { break }
                self.handleEvent(ev, handle: handle)
            }
        }
    }

    private func handleEvent(_ ev: mpv_event, handle: OpaquePointer) {
        switch ev.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            publishProperty(handle: handle, replyId: ev.reply_userdata)
        case MPV_EVENT_PLAYBACK_RESTART:
            guard !currentLoadStopped else { return }
            currentLoadRenderedMedia = true
            notifyOwner { $0.applyConnecting(false) }
        case MPV_EVENT_LOG_MESSAGE:
            if let data = ev.data {
                let msg = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                let prefix = msg.prefix.map { String(cString: $0) } ?? ""
                let text = msg.text.map { String(cString: $0) } ?? ""
                let clean = text.trimmingCharacters(in: .newlines)
                if msg.log_level.rawValue <= MPV_LOG_LEVEL_WARN.rawValue && !clean.isEmpty {
                    let entry = prefix.isEmpty ? clean : "[\(prefix)] \(clean)"
                    recentErrorLogs.append(entry)
                    if recentErrorLogs.count > 16 {
                        recentErrorLogs.removeFirst(recentErrorLogs.count - 16)
                    }
                }
                #if DEBUG
                print("mpv[\(prefix)]: \(clean)")
                fflush(stdout)
                #else
                NSLog("mpv[%@]: %@", prefix, clean)
                #endif
            }
        case MPV_EVENT_END_FILE:
            guard !currentLoadStopped else { return }
            if let data = ev.data {
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end.reason == MPV_END_FILE_REASON_ERROR {
                    let mpvErrText = String(cString: mpv_error_string(end.error))
                    let classified = classifyError(mpvErrorCode: end.error, mpvErrorText: mpvErrText, logs: recentErrorLogs)
                    postPlaybackError(classified)
                } else if end.reason == MPV_END_FILE_REASON_EOF && currentLoadIsLive && !currentLoadRenderedMedia {
                    let detail = recentErrorLogs.last ?? "EOF (no media data received)"
                    postPlaybackError(MPVPlaybackError(
                        origin: .streamSource,
                        titleKey: "tv.playback.err.empty.title",
                        detailKey: "tv.playback.err.empty.detail",
                        technicalDetail: detail
                    ))
                }
            }
        default:
            break
        }
    }

    private func classifyError(mpvErrorCode: CInt, mpvErrorText: String, logs: [String]) -> MPVPlaybackError {
        let joined = logs.joined(separator: " | ").lowercased()
        let lastLog = logs.last ?? ""
        let tech = lastLog.isEmpty ? "mpv: \(mpvErrorText)" : "\(lastLog) · mpv: \(mpvErrorText)"

        if joined.contains("404") || joined.contains("not found") {
            return MPVPlaybackError(
                origin: .streamSource,
                titleKey: "tv.playback.err.not_found.title",
                detailKey: "tv.playback.err.not_found.detail",
                technicalDetail: tech
            )
        }
        if joined.contains("401") || joined.contains("403")
            || joined.contains("unauthorized") || joined.contains("forbidden") {
            return MPVPlaybackError(
                origin: .streamSource,
                titleKey: "tv.playback.err.auth.title",
                detailKey: "tv.playback.err.auth.detail",
                technicalDetail: tech
            )
        }
        if joined.contains("500") || joined.contains("502") || joined.contains("503") || joined.contains("504")
            || joined.contains("timed out") || joined.contains("timeout")
            || joined.contains("connection refused") || joined.contains("failed to resolve")
            || joined.contains("server returned") || joined.contains("reset by peer")
            || joined.contains("broken pipe") || joined.contains("network is unreachable") {
            return MPVPlaybackError(
                origin: .streamSource,
                titleKey: "tv.playback.err.server.title",
                detailKey: "tv.playback.err.server.detail",
                technicalDetail: tech
            )
        }
        if joined.contains("failed to recognize file format")
            || joined.contains("invalid data found")
            || joined.contains("no video or audio streams")
            || joined.contains("nothing to play")
            || joined.contains("end of file")
            || mpvErrorCode == MPV_ERROR_UNKNOWN_FORMAT.rawValue
            || mpvErrorCode == MPV_ERROR_NOTHING_TO_PLAY.rawValue {
            return MPVPlaybackError(
                origin: .streamSource,
                titleKey: "tv.playback.err.empty.title",
                detailKey: "tv.playback.err.empty.detail",
                technicalDetail: tech
            )
        }
        if joined.contains("decoder") || joined.contains("codec")
            || joined.contains("video_out") || joined.contains("moltenvk")
            || joined.contains("vulkan") || joined.contains("audiounit")
            || joined.contains("avfoundation") || joined.contains("videotoolbox")
            || mpvErrorCode == MPV_ERROR_VO_INIT_FAILED.rawValue
            || mpvErrorCode == MPV_ERROR_AO_INIT_FAILED.rawValue {
            return MPVPlaybackError(
                origin: .player,
                titleKey: "tv.playback.err.decoder.title",
                detailKey: "tv.playback.err.decoder.detail",
                technicalDetail: tech
            )
        }
        if mpvErrorCode == MPV_ERROR_LOADING_FAILED.rawValue {
            return MPVPlaybackError(
                origin: .streamSource,
                titleKey: "tv.playback.err.server.title",
                detailKey: "tv.playback.err.server.detail",
                technicalDetail: tech
            )
        }
        return MPVPlaybackError(
            origin: .player,
            titleKey: "tv.playback.err.generic.title",
            detailKey: "tv.playback.err.generic.detail",
            technicalDetail: tech
        )
    }

    private func publishProperty(handle: OpaquePointer, replyId: UInt64) {
        switch replyId {
        case 1:
            if currentLoadIsLive && currentLoadMuted { return }
            var v: Double = 0
            _ = mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &v)
            let now = CACurrentMediaTime()
            if now - lastPositionPublishAt < 0.25 { return }
            lastPositionPublishAt = now
            notifyOwner { $0.applyPosition(v) }
        case 2:
            var v: Double = 0
            _ = mpv_get_property(handle, "duration", MPV_FORMAT_DOUBLE, &v)
            notifyOwner { $0.applyDuration(v) }
        case 3:
            var v: CInt = 0
            _ = mpv_get_property(handle, "pause", MPV_FORMAT_FLAG, &v)
            let paused = v != 0
            notifyOwner { $0.applyPaused(paused) }
        case 4:
            let title = fetchString(handle, "media-title")
            notifyOwner { $0.applyMediaTitle(title) }
        case 5:
            var v: Double = 0
            _ = mpv_get_property(handle, "estimated-vf-fps", MPV_FORMAT_DOUBLE, &v)
            notifyOwner {
                $0.applyStreamFPS(v, fallbackOnly: false)
                if $0.deliveredFPS == 0 { $0.applyDeliveredFPS(v) }
            }
        case 6:
            var v: Double = 0
            _ = mpv_get_property(handle, "container-fps", MPV_FORMAT_DOUBLE, &v)
            notifyOwner { $0.applyStreamFPS(v, fallbackOnly: true) }
        case 7:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "frame-drop-count", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applyDroppedFrames(v) }
        case 8:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "vo-delayed-frame-count", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applyDelayedFrames(v) }
        case 9:
            let codec = fetchString(handle, "video-codec")
            notifyOwner { $0.applyVideoCodec(codec) }
        case 10:
            let hw = fetchString(handle, "hwdec-current")
            notifyOwner { $0.applyHwdecCurrent(hw) }
        case 11:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "dwidth", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applyVideoWidth(Int(v)) }
        case 12:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "dheight", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applyVideoHeight(Int(v)) }
        case 13:
            let (video, audio, sub) = fetchTracks(handle)
            notifyOwner { $0.applyTracks(video: video, audio: audio, sub: sub) }
        case 14:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "vid", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applySelectedVideo(v) }
        case 15:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "aid", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applySelectedAudio(v) }
        case 16:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "sid", MPV_FORMAT_INT64, &v)
            notifyOwner { $0.applySelectedSubtitle(v) }
        case 17:
            let gamma = fetchString(handle, "video-params/gamma").lowercased()
            let hdr = gamma == "pq" || gamma == "hlg" || gamma == "st2084"
            notifyOwner { $0.applyIsHDR(hdr) }
        case 18:
            var v: Double = 0
            _ = mpv_get_property(handle, "estimated-display-fps", MPV_FORMAT_DOUBLE, &v)
            if v > 0 {
                notifyOwner { $0.applyDeliveredFPS(v) }
            }
        default:
            break
        }
    }

    private func fetchTracks(_ handle: OpaquePointer) -> ([MPVTrack], [MPVTrack], [MPVTrack]) {
        var count: Int64 = 0
        _ = mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count)
        var video: [MPVTrack] = []
        var audio: [MPVTrack] = []
        var sub: [MPVTrack] = []
        for i in 0..<Int(count) {
            let typeStr = fetchString(handle, "track-list/\(i)/type")
            guard let kind = MPVTrack.Kind(rawValue: typeStr) else { continue }
            var id: Int64 = 0
            _ = mpv_get_property(handle, "track-list/\(i)/id", MPV_FORMAT_INT64, &id)
            let title = fetchOptionalString(handle, "track-list/\(i)/title")
            let lang  = fetchOptionalString(handle, "track-list/\(i)/lang")
            let codec = fetchOptionalString(handle, "track-list/\(i)/codec")
            let track = MPVTrack(id: id, kind: kind, title: title, lang: lang, codec: codec)
            switch kind {
            case .video: video.append(track)
            case .audio: audio.append(track)
            case .sub:   sub.append(track)
            }
        }
        return (video, audio, sub)
    }

    private func fetchOptionalString(_ handle: OpaquePointer, _ name: String) -> String? {
        var cstr: UnsafeMutablePointer<CChar>?
        let st = mpv_get_property(handle, name, MPV_FORMAT_STRING, &cstr)
        defer { if let cstr { mpv_free(cstr) } }
        guard st >= 0, let cstr else { return nil }
        let out = String(cString: cstr)
        return out.isEmpty ? nil : out
    }

    private func fetchString(_ handle: OpaquePointer, _ name: String) -> String {
        var cstr: UnsafeMutablePointer<CChar>?
        _ = mpv_get_property(handle, name, MPV_FORMAT_STRING, &cstr)
        let out = cstr.map { String(cString: $0) } ?? ""
        if let cstr { mpv_free(cstr) }
        return out
    }

    private func postError(_ msg: String) {
        postPlaybackError(MPVPlaybackError(
            origin: .player,
            titleKey: "tv.playback.err.decoder.title",
            detailKey: "tv.playback.err.decoder.detail",
            technicalDetail: msg
        ))
    }

    private func postPlaybackError(_ err: MPVPlaybackError) {
        NSLog("MPVPlayer error [%@]: %@", err.titleKey, err.technicalDetail)
        notifyOwner { $0.applyPlaybackError(err) }
    }

    private func destroyHandleSync() {
        stateLock.lock()
        if isDisposed {
            stateLock.unlock()
            return
        }
        isDisposed = true
        let handle = mpv
        let token = retained
        mpv = nil
        retained = nil
        pendingLoad = nil
        stateLock.unlock()

        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
        }
        token?.release()
    }
}
