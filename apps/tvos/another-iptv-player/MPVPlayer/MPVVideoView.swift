import AVFoundation
import AVKit
import CoreMedia
import QuartzCore
import UIKit

/// Workaround for MoltenVK occasionally resetting drawableSize to 1×1 during presentation,
/// which would otherwise cause flicker or a stuck 1×1 surface (mpv-player/mpv#13651).
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

final class MPVVideoView: UIView {
    private weak var player: MPVPlayer?
    private let metalLayer = MPVMetalLayer()
    private var lastAppliedRefreshRate: Float = 0
    private var bgObserver: NSObjectProtocol?
    private var fgObserver: NSObjectProtocol?
    var isActiveDisplay: Bool = true

    init(player: MPVPlayer, isActiveDisplay: Bool = true) {
        self.player = player
        self.isActiveDisplay = isActiveDisplay
        super.init(frame: .zero)

        isOpaque = true
        backgroundColor = .black

        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        #if targetEnvironment(simulator)
        metalLayer.contentsScale = 1.0
        #else
        metalLayer.contentsScale = UIScreen.main.nativeScale
        #endif
        layer.addSublayer(metalLayer)

        player.attach(metalLayer: metalLayer)

        bgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.player?.pause()
                self?.player?.setVideoEnabled(false)
            }
        }
        fgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActiveDisplay else { return }
                self.player?.setVideoEnabled(true)
                self.player?.play()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
        if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if !targetEnvironment(simulator)
        if let scale = window?.windowScene?.screen.nativeScale, scale > 0 {
            metalLayer.contentsScale = scale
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
        guard isActiveDisplay else { return }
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

    /// Tears down the mpv Metal surface cleanly when SwiftUI dismisses the player.
    func teardown() {
        #if !targetEnvironment(simulator)
        if let window, window.responds(to: NSSelectorFromString("avDisplayManager")) {
            window.avDisplayManager.preferredDisplayCriteria = nil
        }
        #endif
        if let bgObserver {
            NotificationCenter.default.removeObserver(bgObserver)
            self.bgObserver = nil
        }
        if let fgObserver {
            NotificationCenter.default.removeObserver(fgObserver)
            self.fgObserver = nil
        }
        player?.detachSurface()
        player = nil
    }
}
