import Combine
import Foundation
import GLKit
import QuartzCore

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

/// Thread-safe dirty flag shared between mpv's background render-update callback
/// and the main-thread CADisplayLink tick. Kept `nonisolated` so mpv's C threads
/// never enter `@MainActor` isolation.
final nonisolated class MPVRenderSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = false

    func markDirty() {
        lock.lock()
        dirty = true
        lock.unlock()
    }

    func consumeDirty() -> Bool {
        lock.lock()
        let wasDirty = dirty
        dirty = false
        lock.unlock()
        return wasDirty
    }
}

/// Main-actor observable wrapper consumed by SwiftUI views. All libmpv C state,
/// background queue work, and C callbacks live in `nonisolated MPVCore` so
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` never triggers actor-executor
/// crashes on mpv's internal threads.
@MainActor
public final class MPVPlayer: ObservableObject {
    @Published public private(set) var isPaused = true
    @Published public private(set) var position: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var mediaTitle: String = ""
    @Published public private(set) var errorMessage: String?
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

    func attach(glContext: EAGLContext, renderSignal: MPVRenderSignal) {
        core.attach(glContext: glContext, renderSignal: renderSignal)
    }

    func detachGL() {
        core.detachGL()
    }

    func hasNewFrameToRender(glContext: EAGLContext) -> Bool {
        core.pollRenderUpdate(glContext: glContext)
    }

    public func load(_ url: URL, startAt seconds: TimeInterval = 0) {
        errorMessage = nil
        streamFPS = 0
        videoWidth = 0
        videoHeight = 0
        isHDR = false
        core.load(url, startAt: seconds)
    }

    public func play() { core.setPaused(false) }
    public func pause() { core.setPaused(true) }
    public func togglePause() { core.togglePause() }
    public func seek(to seconds: TimeInterval) { core.seek(to: seconds) }
    public func seekRelative(_ offset: TimeInterval) { core.seekRelative(offset) }
    public func selectTrack(kind: MPVTrack.Kind, id: Int64) { core.selectTrack(kind: kind, id: id) }
    public func dispose() { core.dispose() }

    public func drawGL(fbo: GLint, width: Int32, height: Int32) {
        core.drawGL(fbo: fbo, width: width, height: height)
    }

    // MARK: - Main-actor property updates called from MPVCore

    fileprivate func applyPosition(_ v: TimeInterval) { position = v }
    fileprivate func applyDuration(_ v: TimeInterval) { duration = v }
    fileprivate func applyPaused(_ v: Bool) { isPaused = v }
    fileprivate func applyMediaTitle(_ v: String) { mediaTitle = v }
    fileprivate func applyError(_ v: String) { errorMessage = v }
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
    fileprivate func applyVideoWidth(_ v: Int) { videoWidth = v }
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

// MARK: - Nonisolated libmpv engine core

private final nonisolated class MPVCore: @unchecked Sendable {
    private static let wakeupCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { userdata in
        guard let userdata else { return }
        Unmanaged<MPVCore>.fromOpaque(userdata).takeUnretainedValue().drainEvents()
    }

    /// Invoked on mpv's internal threads. Per render.h, this callback MUST NOT
    /// call any libmpv or OpenGL API; it only flips a lock-protected dirty flag
    /// consumed on the main thread's CADisplayLink tick.
    private static let updateCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { userdata in
        guard let userdata else { return }
        Unmanaged<MPVCore>.fromOpaque(userdata).takeUnretainedValue().signalRenderUpdate()
    }

    private static let glFrameworkHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_NOW)
    }()

    private static let getProcAddress: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Int8>?) -> UnsafeMutableRawPointer? = { _, name in
        guard let name else { return nil }
        if let handle = MPVCore.glFrameworkHandle,
           let sym = dlsym(handle, name) {
            return sym
        }
        return dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }

    private let queue = DispatchQueue(label: "MPVPlayer.mpv", qos: .userInitiated)
    private let stateLock = NSLock()
    private var mpv: OpaquePointer?
    private var renderCtx: OpaquePointer?
    private var retained: Unmanaged<MPVCore>?
    private var isDisposed = false
    private var glContext: EAGLContext?
    private var renderSignal: MPVRenderSignal?
    private var pendingLoad: (url: URL, startAt: TimeInterval)?
    private weak var owner: MPVPlayer?

    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsWindowCount: Int = 0
    private var lastPositionPublishAt: CFTimeInterval = 0

    func bind(owner: MPVPlayer) {
        stateLock.lock()
        self.owner = owner
        stateLock.unlock()
    }

    func attach(glContext: EAGLContext, renderSignal: MPVRenderSignal) {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        guard !isDisposed else {
            stateLock.unlock()
            return
        }
        self.glContext = glContext
        self.renderSignal = renderSignal
        let alreadyBootstrapped = mpv != nil
        let hasRenderCtx = renderCtx != nil
        stateLock.unlock()

        let previous = EAGLContext.current()
        EAGLContext.setCurrent(glContext)
        defer { EAGLContext.setCurrent(previous) }

        if !alreadyBootstrapped { bootstrap() }
        if !hasRenderCtx { createRenderContext() }

        stateLock.lock()
        let queued = pendingLoad
        pendingLoad = nil
        stateLock.unlock()

        if let queued {
            load(queued.url, startAt: queued.startAt)
        }
    }

    /// Must be called on the main (render) thread while the GLKView is being
    /// dismantled so `mpv_render_context_free` runs with the original EAGLContext
    /// current and strictly before `mpv_terminate_destroy`.
    func detachGL() {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        let ctx = renderCtx
        let gl = glContext
        renderCtx = nil
        renderSignal = nil
        glContext = nil
        stateLock.unlock()

        guard let ctx else { return }
        mpv_render_context_set_update_callback(ctx, nil, nil)
        let previous = EAGLContext.current()
        if let gl { EAGLContext.setCurrent(gl) }
        mpv_render_context_free(ctx)
        EAGLContext.setCurrent(previous)
    }

    /// Called on the main (render) thread during CADisplayLink tick with the
    /// EAGLContext made current. Per render.h, `mpv_render_context_update` must
    /// run on the render thread with the GL context current, never inside the
    /// update callback.
    func pollRenderUpdate(glContext: EAGLContext) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        let ctx = renderCtx
        let disposed = isDisposed
        stateLock.unlock()
        guard let ctx, !disposed else { return false }

        if EAGLContext.current() !== glContext {
            EAGLContext.setCurrent(glContext)
        }
        let flags = mpv_render_context_update(ctx)
        return (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0
    }

    func load(_ url: URL, startAt seconds: TimeInterval) {
        NSLog("MPVPlayer: loading %@ startAt=%f", url.absoluteString, seconds)
        stateLock.lock()
        if isDisposed {
            stateLock.unlock()
            return
        }
        if mpv == nil {
            pendingLoad = (url, seconds)
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self, let handle = self.activeHandle() else { return }
            var tokens = ["loadfile", url.absoluteString, "replace"]
            if seconds > 1.0 {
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

    func dispose() {
        // Ensure OpenGL render context is freed on the main thread before destroying mpv.
        if Thread.isMainThread {
            detachGL()
            queue.async { [self] in
                self.destroyHandleSync()
            }
        } else {
            DispatchQueue.main.async { [self] in
                self.detachGL()
                self.queue.async { [self] in
                    self.destroyHandleSync()
                }
            }
        }
    }

    func drawGL(fbo: GLint, width: Int32, height: Int32) {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        let ctx = renderCtx
        let disposed = isDisposed
        stateLock.unlock()
        guard let ctx, !disposed, width > 0, height > 0 else { return }

        var fboParam = mpv_opengl_fbo(
            fbo: CInt(fbo),
            w: CInt(width),
            h: CInt(height),
            internal_format: 0
        )
        var flipY: CInt = 1
        // Do not block the main thread waiting for presentation target time;
        // CADisplayLink paces presentation at the TV's native refresh rate.
        var blockForTargetTime: CInt = 0

        withUnsafeMutablePointer(to: &fboParam) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                withUnsafeMutablePointer(to: &blockForTargetTime) { blockPtr in
                    var params: [mpv_render_param] = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: blockPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    _ = params.withUnsafeMutableBufferPointer { buf in
                        mpv_render_context_render(ctx, buf.baseAddress)
                    }
                }
            }
        }
        _ = mpv_render_context_report_swap(ctx)

        let now = CACurrentMediaTime()
        if fpsWindowStart == 0 { fpsWindowStart = now }
        fpsWindowCount += 1
        let elapsed = now - fpsWindowStart
        if elapsed >= 1.0 {
            let fps = Double(fpsWindowCount) / elapsed
            fpsWindowStart = now
            fpsWindowCount = 0
            notifyOwner { $0.applyDeliveredFPS(fps) }
        }
    }

    // MARK: - Private

    private func activeHandle() -> OpaquePointer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isDisposed else { return nil }
        return mpv
    }

    private func signalRenderUpdate() {
        stateLock.lock()
        let signal = isDisposed ? nil : renderSignal
        stateLock.unlock()
        signal?.markDirty()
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

    private func bootstrap() {
        guard let handle = mpv_create() else {
            postError("mpv_create failed")
            return
        }

        _ = mpv_set_option_string(handle, "vo", "libmpv")
        #if targetEnvironment(simulator)
        _ = mpv_set_option_string(handle, "hwdec", "no")
        #else
        // videotoolbox-copy uses Apple TV's VideoToolbox hardware decoder for 4K 60fps
        // HEVC/H.264/VP9 while uploading standard textures into OpenGL ES 3 safely
        // (avoids CVOpenGLESTextureCache crashes on 10-bit HDR / interlaced IPTV).
        _ = mpv_set_option_string(handle, "hwdec", "videotoolbox-copy")
        #endif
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
        _ = mpv_set_option_string(handle, "scale", "bilinear")
        _ = mpv_set_option_string(handle, "dscale", "bilinear")
        _ = mpv_set_option_string(handle, "cscale", "bilinear")
        _ = mpv_set_option_string(handle, "vd-lavc-threads", "0")
        _ = mpv_set_option_string(handle, "tone-mapping", "hable")
        _ = mpv_set_option_string(handle, "hdr-compute-peak", "no")
        _ = mpv_set_option_string(handle, "hwdec-codecs", "all")
        _ = mpv_set_option_string(handle, "osd-level", "0")
        _ = mpv_set_option_string(handle, "osd-on-seek", "no")
        _ = mpv_set_option_string(handle, "osc", "no")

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
        _ = mpv_request_log_messages(handle, "warn")
        observeProperties(handle: handle)
        createRenderContext()
    }

    private func createRenderContext() {
        stateLock.lock()
        let handle = mpv
        let hasGL = glContext != nil
        let existingCtx = renderCtx
        let token = retained
        stateLock.unlock()

        guard let handle, hasGL, existingCtx == nil else { return }

        let apiType = strdup(MPV_RENDER_API_TYPE_OPENGL)!
        defer { free(apiType) }

        var gl = mpv_opengl_init_params(
            get_proc_address: Self.getProcAddress,
            get_proc_address_ctx: nil
        )
        // Keep ADVANCED_CONTROL disabled (0) so pausing CADisplayLink (e.g. tvOS
        // Control Center / app backgrounding) can never deadlock mpv's core thread.
        var advanced: CInt = 0

        var ctx: OpaquePointer?
        let st: CInt = withUnsafeMutablePointer(to: &gl) { glPtr in
            withUnsafeMutablePointer(to: &advanced) { advPtr in
                var params: [mpv_render_param] = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType),
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_ADVANCED_CONTROL, data: advPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return params.withUnsafeMutableBufferPointer { buf in
                    mpv_render_context_create(&ctx, handle, buf.baseAddress)
                }
            }
        }
        if st < 0 {
            postError("render_context_create: \(String(cString: mpv_error_string(st)))")
            return
        }

        stateLock.lock()
        renderCtx = ctx
        stateLock.unlock()

        if let ctx, let token {
            mpv_render_context_set_update_callback(ctx, Self.updateCallback, token.toOpaque())
        }
    }

    private func observeProperties(handle: OpaquePointer) {
        let props: [(UInt64, String, mpv_format)] = [
            (1, "time-pos", MPV_FORMAT_DOUBLE),
            (2, "duration", MPV_FORMAT_DOUBLE),
            (3, "pause", MPV_FORMAT_FLAG),
            (4, "media-title", MPV_FORMAT_STRING),
            (5, "estimated-vf-fps", MPV_FORMAT_DOUBLE),
            (6, "container-fps", MPV_FORMAT_DOUBLE),
            (7, "vo-drop-frame-count", MPV_FORMAT_INT64),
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
        case MPV_EVENT_LOG_MESSAGE:
            if let data = ev.data {
                let msg = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                let prefix = msg.prefix.map { String(cString: $0) } ?? ""
                let text = msg.text.map { String(cString: $0) } ?? ""
                NSLog("mpv[%@]: %@", prefix, text.trimmingCharacters(in: .newlines))
            }
        case MPV_EVENT_END_FILE:
            if let data = ev.data {
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end.reason == MPV_END_FILE_REASON_ERROR {
                    postError("playback ended: \(String(cString: mpv_error_string(end.error)))")
                }
            }
        default:
            break
        }
    }

    private func publishProperty(handle: OpaquePointer, replyId: UInt64) {
        switch replyId {
        case 1:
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
            notifyOwner { $0.applyStreamFPS(v, fallbackOnly: false) }
        case 6:
            var v: Double = 0
            _ = mpv_get_property(handle, "container-fps", MPV_FORMAT_DOUBLE, &v)
            notifyOwner { $0.applyStreamFPS(v, fallbackOnly: true) }
        case 7:
            var v: Int64 = 0
            _ = mpv_get_property(handle, "vo-drop-frame-count", MPV_FORMAT_INT64, &v)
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
        NSLog("MPVPlayer: %@", msg)
        notifyOwner { $0.applyError(msg) }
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
