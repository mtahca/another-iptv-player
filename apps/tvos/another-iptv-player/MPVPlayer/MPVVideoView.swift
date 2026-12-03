import AVFoundation
import AVKit
import CoreMedia
import GLKit
import UIKit

final class MPVVideoView: GLKView {
    private weak var player: MPVPlayer?
    private var displayLink: CADisplayLink?
    private let renderLock = NSLock()
    private var needsRender = false
    private var lastAppliedRefreshRate: Float = 0

    init(player: MPVPlayer) {
        let context = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2)!
        self.player = player
        super.init(frame: .zero, context: context)

        drawableColorFormat = .RGBA8888
        drawableDepthFormat = .formatNone
        drawableStencilFormat = .formatNone
        enableSetNeedsDisplay = false
        isOpaque = true
        backgroundColor = .black

        // The simulator's OpenGL ES pipeline is software-rasterized; rendering
        // at 2× costs ~4× more CPU per frame. Stay at 1× on the simulator so
        // playback doesn't stall at single-digit FPS, and render at full native
        // scale (3840×2160 on Apple TV 4K) on hardware.
        #if targetEnvironment(simulator)
        contentScaleFactor = 1.0
        #else
        contentScaleFactor = UIScreen.main.scale
        #endif

        player.attach(glContext: context) { [weak self] in
            self?.requestRender()
        }

        let link = CADisplayLink(target: self, selector: #selector(tick))
        #if targetEnvironment(simulator)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        #else
        // Full 60fps headroom for 4K 60fps streams, while allowing 24/25/30/50/60 cadence.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
        #endif
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if !targetEnvironment(simulator)
        if let scale = window?.windowScene?.screen.scale, scale > 0 {
            contentScaleFactor = scale
        }
        #endif
        if let player {
            updateDisplayCriteria(
                refreshRate: player.streamFPS,
                width: player.videoWidth,
                height: player.videoHeight
            )
        }
    }

    /// Communicates the stream's frame rate & resolution to Apple TV's AVDisplayManager
    /// so Match Frame Rate switches HDMI output cleanly (e.g. 4K 60Hz / 50Hz / 24Hz).
    func updateDisplayCriteria(refreshRate: Double, width: Int, height: Int) {
        #if !targetEnvironment(simulator)
        guard let window else { return }
        guard refreshRate >= 23.0, refreshRate <= 61.0 else { return }
        let quantized = Float((refreshRate * 100).rounded() / 100)
        guard abs(quantized - lastAppliedRefreshRate) >= 0.05 else { return }

        var formatDesc: CMVideoFormatDescription?
        let extensions: NSDictionary = [
            kCMFormatDescriptionExtension_ColorPrimaries as String: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction as String: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: Int32(max(width, 1920)),
            height: Int32(max(height, 1080)),
            extensions: extensions,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr, let formatDesc else { return }
        lastAppliedRefreshRate = quantized
        window.avDisplayManager.preferredDisplayCriteria = AVDisplayCriteria(
            refreshRate: quantized,
            formatDescription: formatDesc
        )
        #endif
    }

    /// Stop the display link *synchronously* before the view leaves the hierarchy.
    /// Without this, `CADisplayLink(target: self, ...)` keeps `self` alive (retain
    /// cycle), so `deinit` never fires and `tick()` keeps running after the player
    /// has been disposed — which crashes inside `mpv_render_context_render`.
    func teardown() {
        #if !targetEnvironment(simulator)
        window?.avDisplayManager.preferredDisplayCriteria = nil
        #endif
        displayLink?.invalidate()
        displayLink = nil
        player = nil
    }

    private func requestRender() {
        renderLock.lock()
        needsRender = true
        renderLock.unlock()
    }

    private func consumeRenderFlag() -> Bool {
        renderLock.lock()
        let shouldRender = needsRender
        needsRender = false
        renderLock.unlock()
        return shouldRender
    }

    @objc private func tick() {
        guard consumeRenderFlag(), let player else { return }

        if EAGLContext.current() !== context {
            EAGLContext.setCurrent(context)
        }
        bindDrawable()
        let w = Int32(drawableWidth)
        let h = Int32(drawableHeight)
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
        player.drawGL(fbo: fbo, width: w, height: h)
        display()
    }
}
