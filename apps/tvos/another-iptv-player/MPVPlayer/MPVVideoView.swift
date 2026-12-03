import AVFoundation
import AVKit
import CoreMedia
import GLKit
import UIKit

final class MPVVideoView: GLKView {
    private weak var player: MPVPlayer?
    private var displayLink: CADisplayLink?
    private let renderSignal = MPVRenderSignal()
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

        // Render at full native scale (3840×2160 on Apple TV 4K) on hardware;
        // stay at 1× on simulator where OpenGL ES is software-rasterized.
        #if targetEnvironment(simulator)
        contentScaleFactor = 1.0
        #else
        contentScaleFactor = UIScreen.main.scale
        #endif

        player.attach(glContext: context, renderSignal: renderSignal)

        let link = CADisplayLink(target: self, selector: #selector(tick))
        #if targetEnvironment(simulator)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        #else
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
        // Reference AVDisplayManager directly so DEAD_CODE_STRIPPING never drops
        // AVKit.framework (which provides the UIWindow.avDisplayManager category).
        _ = AVDisplayManager.self
        guard let window, window.responds(to: NSSelectorFromString("avDisplayManager")) else { return }
        guard width > 0, height > 0, refreshRate >= 23.0, refreshRate <= 61.0 else { return }
        let quantized = Float((refreshRate * 100).rounded() / 100)
        guard abs(quantized - lastAppliedRefreshRate) >= 0.05 else { return }

        var formatDesc: CMVideoFormatDescription?
        let extensions: NSDictionary = [
            kCMFormatDescriptionExtension_ColorPrimaries as String: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction as String: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        // Use uncompressed pixel format so no codec-specific hvcC/avcC atom is required.
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_422YpCbCr8,
            width: Int32(width),
            height: Int32(height),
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

    /// Stop the display link and free the OpenGL render context synchronously
    /// on the main thread before SwiftUI tears down the view / player.
    func teardown() {
        #if !targetEnvironment(simulator)
        if let window, window.responds(to: NSSelectorFromString("avDisplayManager")) {
            window.avDisplayManager.preferredDisplayCriteria = nil
        }
        #endif
        displayLink?.invalidate()
        displayLink = nil
        player?.detachGL()
        player = nil
    }

    override func draw(_ rect: CGRect) {
        guard let player else { return }
        let w = Int32(drawableWidth)
        let h = Int32(drawableHeight)
        guard w > 0, h > 0 else { return }
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &fbo)
        player.drawGL(fbo: fbo, width: w, height: h)
    }

    @objc private func tick() {
        guard renderSignal.consumeDirty(), let player, window != nil else { return }
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Poll mpv_render_context_update on the render thread with EAGLContext current.
        guard player.hasNewFrameToRender(glContext: context) else { return }
        display()
    }
}
