import Combine
import QuartzCore
import SwiftUI
import UIKit

/// iOS Kontrol Merkezi’ndeki dikey kapsül kaydırıcı görünümü: sol parlaklık, sağ sistem sesi.
///
/// Yerleşim: sol/sağ kenarlarda dikey ortada. `safeAreaInsets` ile çentik alanından uzak tutulur.
/// Compact horizontal size class'ta (iPhone) slider daraltılıp (52pt) portrait'te centerTransport
/// ile yatayda çakışması önlenir; regular size class'ta (iPad) normal genişlik.
struct PlayerControlCenterStyleEdgeSliders: View {
  /// Both models are observed here and nowhere in the player body: a brightness or
  /// volume change re-evaluates the two capsules only.
  @ObservedObject var brightness: ScreenBrightnessModel
  @ObservedObject var systemVolume: SystemVolumeBridge
  var safeAreaInsets: EdgeInsets
  var isCompactWidth: Bool
  var onInteraction: () -> Void

  private var trackWidth: CGFloat { isCompactWidth ? 52 : 64 }
  private var trackHeight: CGFloat { isCompactWidth ? 160 : 180 }

  var body: some View {
    ZStack {
      PlayerCCVerticalSlider(
        value: Binding(
          get: { Double(brightness.brightness) },
          set: { brightness.setBrightness(CGFloat($0)) }
        ),
        // Publishes on every frame of a drag, which is cheap now: this view is the
        // model's only observer.
        onLiveChange: { brightness.setBrightness(CGFloat($0)) },
        symbolName: { _ in "sun.max.fill" },
        accessibilityLabel: L("player.brightness"),
        accessibilityValueFormat: { "\(Int(round($0 * 100)))%" },
        trackWidth: trackWidth,
        trackHeight: trackHeight,
        onInteraction: onInteraction
      )
      .padding(.leading, 16 + safeAreaInsets.leading)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

      PlayerCCVerticalSlider(
        value: Binding(
          get: { Double(systemVolume.outputVolume) },
          set: { systemVolume.setOutputVolume(Float($0)) }
        ),
        // Changes the system volume without publishing; the bridge publishes when the
        // drag ends, so dragging does not re-evaluate the player body per touch-move.
        onLiveChange: { systemVolume.previewOutputVolume(Float($0)) },
        symbolName: { Self.volumeSymbolName(for: $0) },
        accessibilityLabel: L("player.volume"),
        accessibilityValueFormat: { "\(Int(round($0 * 100)))%" },
        trackWidth: trackWidth,
        trackHeight: trackHeight,
        onInteraction: onInteraction
      )
      .padding(.trailing, 16 + safeAreaInsets.trailing)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
  }

  /// Takes the value the capsule is drawing (finger-driven during a drag), not the
  /// published one, so the glyph keeps up with the fill.
  private static func volumeSymbolName(for volume: Double) -> String {
    let t = min(max(volume, 0), 1)
    if t < 0.001 { return "speaker.slash.fill" }
    if t < 0.34 { return "speaker.wave.1.fill" }
    if t < 0.67 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
  }
}

// MARK: - Screen brightness

/// System screen brightness for the in-player capsule. Owned by `VideoPlayerController`
/// as a plain `let` and observed only by the edge sliders: brightness used to be a
/// published value of the controller itself, so every step of a drag (and every change
/// made in Control Center) re-evaluated the whole player body.
///
/// Main-thread state.
final class ScreenBrightnessModel: ObservableObject {
  /// 0...1. Follows changes made outside the app through `brightnessDidChange`.
  @Published private(set) var brightness: CGFloat
  /// Non-zero only when the active display ignores programmatic `UIScreen.brightness`
  /// writes (for example on multi-display / foldable Duo modes or Simulator).
  @Published private(set) var softwareDimmingOpacity: Double = 0

  /// The `UIScreen` currently hosting the player window (updated on display changes,
  /// including iPhone Duo outer/inner screen transitions).
  private weak var attachedScreen: UIScreen?
  /// System brightness before the app's first in-player adjustment; restored on teardown
  /// so leaving the player never strands the whole device at the in-video level.
  private var brightnessToRestore: CGFloat?
  /// Screen that received the override, so teardown restores the same screen.
  private weak var screenToRestore: UIScreen?
  /// The level the app last wrote while its override is active. The change
  /// notification carries no author, so this is how an echo of the app's own write is
  /// told from a change made elsewhere (Control Center, Settings, the system).
  private var lastAppWrittenBrightness: CGFloat?
  /// Set when programmatic writes to `activeScreen.brightness` have no effect on the
  /// hardware backlight, engaging the smooth software dimming fallback overlay.
  private var usesSoftwareDimmingFallback = false
  private var softwareFallbackBaseline: CGFloat = 1
  private var hardwareVerifyTask: Task<Void, Never>?
  private var brightnessObservation: AnyCancellable?

  private var activeScreen: UIScreen? {
    attachedScreen ?? ActiveWindowScreen.current
  }

  init() {
    let initial = ActiveWindowScreen.current?.brightness ?? 0.5
    brightness = initial
    softwareFallbackBaseline = initial
    brightnessObservation = NotificationCenter.default
      .publisher(for: UIScreen.brightnessDidChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] notification in
        guard let self else { return }
        let currentScreen = self.activeScreen
        if let notifiedScreen = notification.object as? UIScreen,
           let currentScreen,
           notifiedScreen !== currentScreen {
          return
        }
        guard let current = currentScreen?.brightness else { return }
        // Hardware brightness did respond to our write: disable any software fallback.
        if let lastWritten = self.lastAppWrittenBrightness,
           !ScreenBrightnessOverridePolicy.isExternalChange(
             current: current, lastAppWritten: lastWritten
           ) {
          self.hardwareVerifyTask?.cancel()
          self.hardwareVerifyTask = nil
          if self.usesSoftwareDimmingFallback {
            self.usesSoftwareDimmingFallback = false
          }
          if self.softwareDimmingOpacity != 0 {
            self.softwareDimmingOpacity = 0
          }
        }
        // A level the app did not write is the user's (or the system's) choice: the
        // override is over, and nothing puts the old level back on top of it later.
        if self.brightnessToRestore != nil,
           ScreenBrightnessOverridePolicy.isExternalChange(
             current: current, lastAppWritten: self.lastAppWrittenBrightness
           ) {
          self.brightnessToRestore = nil
          self.screenToRestore = nil
          self.lastAppWrittenBrightness = nil
          self.usesSoftwareDimmingFallback = false
          if self.softwareDimmingOpacity != 0 {
            self.softwareDimmingOpacity = 0
          }
        }
        if !self.usesSoftwareDimmingFallback, self.brightness != current {
          self.brightness = current
        }
      }
  }

  deinit {
    hardwareVerifyTask?.cancel()
  }

  /// Binds this model to the player window's live `UIScreen` (essential on iPhone Duo
  /// when folding/unfolding between outer and inner displays).
  func attach(screen: UIScreen?) {
    guard let screen, screen !== attachedScreen else { return }
    let previousScreen = attachedScreen
    attachedScreen = screen
    hardwareVerifyTask?.cancel()
    hardwareVerifyTask = nil

    if let restore = brightnessToRestore,
       let previousScreen,
       previousScreen !== screen {
      // Restore the old display before switching override tracking to the new display.
      previousScreen.brightness = restore
      brightnessToRestore = screen.brightness
      screenToRestore = screen
      usesSoftwareDimmingFallback = false
      softwareFallbackBaseline = screen.brightness
      applyBrightness(brightness, to: screen)
    } else if brightnessToRestore == nil {
      usesSoftwareDimmingFallback = false
      softwareFallbackBaseline = screen.brightness
      if softwareDimmingOpacity != 0 { softwareDimmingOpacity = 0 }
      if brightness != screen.brightness { brightness = screen.brightness }
    }
  }

  /// Sets the screen brightness and publishes it.
  func setBrightness(_ value: CGFloat) {
    let clamped = min(max(value, 0), 1)
    let screen = activeScreen
    if brightnessToRestore == nil, let screen {
      brightnessToRestore = screen.brightness
      screenToRestore = screen
      softwareFallbackBaseline = screen.brightness
    }
    // Before the write: its echo is compared against this.
    lastAppWrittenBrightness = clamped
    if let screen {
      applyBrightness(clamped, to: screen)
    } else {
      usesSoftwareDimmingFallback = true
      updateSoftwareDimming(for: clamped)
    }
    if brightness != clamped { brightness = clamped }
  }

  private func applyBrightness(_ clamped: CGFloat, to screen: UIScreen) {
    let beforeWrite = screen.brightness
    screen.brightness = clamped
    let afterWrite = screen.brightness

    if !ScreenBrightnessFallbackPolicy.hardwareWriteIgnored(
      before: beforeWrite, after: afterWrite, target: clamped
    ) {
      if abs(afterWrite - clamped) <= ScreenBrightnessFallbackPolicy.syncConfirmationTolerance {
        hardwareVerifyTask?.cancel()
        hardwareVerifyTask = nil
        usesSoftwareDimmingFallback = false
        if softwareDimmingOpacity != 0 { softwareDimmingOpacity = 0 }
      } else if usesSoftwareDimmingFallback {
        updateSoftwareDimming(for: clamped)
      }
      return
    }

    if usesSoftwareDimmingFallback {
      updateSoftwareDimming(for: clamped)
      return
    }

    // Give hardware brightness a short settle window in case the display updates
    // asynchronously; do NOT cancel an already-running check on subsequent drag frames
    // so the fallback activates smoothly mid-drag if the display is unresponsive.
    guard hardwareVerifyTask == nil else { return }
    let baselineAtCheckStart = beforeWrite
    let expectedTarget = clamped
    hardwareVerifyTask = Task { @MainActor [weak self, weak screen] in
      try? await Task.sleep(nanoseconds: 140_000_000)
      guard !Task.isCancelled, let self, let screen else { return }
      self.hardwareVerifyTask = nil
      let currentTarget = self.lastAppWrittenBrightness ?? expectedTarget
      if ScreenBrightnessFallbackPolicy.hardwareWriteIgnored(
        before: baselineAtCheckStart, after: screen.brightness, target: currentTarget
      ) {
        self.usesSoftwareDimmingFallback = true
        self.softwareFallbackBaseline = screen.brightness
        self.updateSoftwareDimming(for: currentTarget)
      }
    }
  }

  private func updateSoftwareDimming(for target: CGFloat) {
    let next = ScreenBrightnessFallbackPolicy.softwareDimmingOpacity(
      for: target,
      hardwareBaseline: softwareFallbackBaseline
    )
    if abs(softwareDimmingOpacity - next) > 0.001 {
      softwareDimmingOpacity = next
    }
  }

  /// Puts back the brightness the device had before the first in-player adjustment.
  /// Called when the player is torn down or minimized; a no-op if nothing was adjusted,
  /// or if the level was changed outside the app since.
  func restoreBrightnessIfAdjusted() {
    hardwareVerifyTask?.cancel()
    hardwareVerifyTask = nil
    usesSoftwareDimmingFallback = false
    if softwareDimmingOpacity != 0 { softwareDimmingOpacity = 0 }
    guard let restore = brightnessToRestore else { return }
    let screen = screenToRestore ?? activeScreen
    brightnessToRestore = nil
    screenToRestore = nil
    lastAppWrittenBrightness = nil
    screen?.brightness = restore
    if brightness != restore { brightness = restore }
  }
}

/// Decides when a display ignored a programmatic `UIScreen.brightness` write and maps
/// the slider position to a fallback software dimming overlay opacity.
nonisolated enum ScreenBrightnessFallbackPolicy {
  static let minimumRequestedDelta: CGFloat = 0.04
  static let unchangedTolerance: CGFloat = 0.005
  static let syncConfirmationTolerance: CGFloat = 0.03
  static let maximumDimmingOpacity: Double = 0.85

  static func hardwareWriteIgnored(
    before: CGFloat,
    after: CGFloat,
    target: CGFloat
  ) -> Bool {
    let requestedDelta = abs(target - before)
    guard requestedDelta >= minimumRequestedDelta else { return false }
    return abs(after - before) <= unchangedTolerance
      && abs(after - target) > syncConfirmationTolerance
  }

  static func softwareDimmingOpacity(
    for target: CGFloat,
    hardwareBaseline: CGFloat
  ) -> Double {
    let clampedTarget = min(max(target, 0), 1)
    let baseline = min(max(hardwareBaseline, 0.05), 1)
    guard clampedTarget < baseline else { return 0 }
    let fraction = Double((baseline - clampedTarget) / baseline)
    return min(max(fraction * maximumDimmingOpacity, 0), maximumDimmingOpacity)
  }
}

/// Lightweight UIKit bridge that keeps `ScreenBrightnessModel` attached to the player
/// window's current `UIScreen` across iPhone Duo outer/inner screen transitions.
struct PlayerWindowScreenObserver: UIViewRepresentable {
  let brightness: ScreenBrightnessModel

  func makeUIView(context: Context) -> ObserverView {
    let view = ObserverView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    view.onScreenChanged = { [weak brightness] screen in
      brightness?.attach(screen: screen)
    }
    return view
  }

  func updateUIView(_ uiView: ObserverView, context: Context) {
    uiView.onScreenChanged = { [weak brightness] screen in
      brightness?.attach(screen: screen)
    }
    uiView.reportCurrentScreen()
  }

  final class ObserverView: UIView {
    var onScreenChanged: ((UIScreen?) -> Void)?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      reportCurrentScreen()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      reportCurrentScreen()
    }

    func reportCurrentScreen() {
      guard let screen = window?.windowScene?.screen else { return }
      onScreenChanged?(screen)
    }
  }
}

/// Draws the fallback software dimmer above the video surface when hardware brightness
/// control is unavailable on the active display. Observes `brightness` locally so drags
/// do not re-run `PlayerView.body`.
struct PlayerSoftwareDimmingLayer: View {
  @ObservedObject var brightness: ScreenBrightnessModel

  var body: some View {
    if brightness.softwareDimmingOpacity > 0.001 {
      Color.black
        .opacity(brightness.softwareDimmingOpacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// Tells an echo of the app's own brightness write from a change made outside the app.
/// Kept free of `UIScreen` so it can be unit-tested.
nonisolated enum ScreenBrightnessOverridePolicy {
  /// The system reports the level it applied, which can differ from the written one by
  /// rounding; anything within this distance is the app's own write coming back.
  static let echoTolerance: CGFloat = 0.01

  /// True when `current` is not the level the app last wrote. False while the app has
  /// written nothing (there is no override to drop then).
  static func isExternalChange(current: CGFloat, lastAppWritten: CGFloat?) -> Bool {
    guard let lastAppWritten else { return false }
    return abs(current - lastAppWritten) > echoTolerance
  }
}

// MARK: - Vertical capsule

/// iOS Kontrol Merkezi stili dikey slider: geniş kapsül, içinde edge-to-edge düz beyaz fill,
/// SF Symbol capsule'ün **içinde** alt ortada; ikon rengi fill seviyesine göre tersine döner
/// (fill üzerinde koyu, material üzerinde beyaz) — Control Center'daki davranışla eşleşir.
private struct PlayerCCVerticalSlider: View {
  /// Committed value: read while no drag is in flight, written when a drag ends and by
  /// the accessibility steps.
  @Binding var value: Double
  /// Applies a drag value to the system while the finger is still down, at most once
  /// per display frame.
  var onLiveChange: (Double) -> Void
  /// Glyph for the value being drawn.
  var symbolName: (Double) -> String
  var accessibilityLabel: String
  var accessibilityValueFormat: (Double) -> String
  var trackWidth: CGFloat = 64
  var trackHeight: CGFloat = 180
  var onInteraction: () -> Void

  @State private var dragStartValue: Double? = nil
  /// Finger-driven value, non-nil only during a drag. The capsule draws this instead of
  /// `value`, so it tracks the finger without waiting for the published value to make
  /// the round trip through the bridge / controller and the parent body.
  @State private var liveValue: Double? = nil
  /// Resets on a cancelled gesture too (`onEnded` does not run then), so a cancelled
  /// drag cannot leave the capsule stuck on `liveValue`.
  @GestureState private var isDragging = false
  @StateObject private var liveCommit = PlayerCCSliderFrameCommit()

  private var cornerRadius: CGFloat { min(trackWidth, trackHeight) * 0.4 }

  private var displayValue: Double { liveValue ?? value }

  private var fillHeight: CGFloat {
    let clamped = min(max(displayValue, 0), 1)
    return CGFloat(clamped) * trackHeight
  }

  /// Ends a drag (finished or cancelled): hands the last finger value to the binding
  /// and gives the display back to the committed value.
  private func finishDrag() {
    liveCommit.cancel()
    dragStartValue = nil
    guard let last = liveValue else { return }
    liveValue = nil
    value = last
  }

  /// İkon capsule'ün altında ~30pt (18 padding + 12 yarı-sembol) civarında oturuyor.
  /// Fill bu eşiği geçince ikon beyaz üzerinde kalır → koyu tona geçir.
  private var symbolIsOverFill: Bool {
    fillHeight >= 36
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      // Material arka plan — tüm rounded rect'i kaplar.
      Rectangle()
        .fill(.ultraThinMaterial)

      // Fill — düz beyaz, edge-to-edge, `clipShape` ile rounded corner'lara uyumlu.
      Rectangle()
        .fill(Color.white.opacity(0.95))
        .frame(height: fillHeight)
        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.88), value: displayValue)

      // SF Symbol — capsule'ün içinde, alt ortada.
      Image(systemName: symbolName(displayValue))
        .font(.system(size: 22, weight: .semibold))
        .foregroundStyle(symbolIsOverFill ? Color.black.opacity(0.82) : Color.white)
        .shadow(
          color: symbolIsOverFill ? .clear : .black.opacity(0.35),
          radius: 2,
          y: 0.5
        )
        .padding(.bottom, 18)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.12), value: symbolIsOverFill)

      // Drag alanı — tüm capsule yüzeyi.
      Color.clear
        .contentShape(Rectangle())
        .gesture(
          // Tap ile anlık sıçrama yerine yalnızca gerçek sürükleme ile değer değiştir.
          // Sürükleme başlangıcındaki değerden itibaren göreceli hareketle güncelle.
          DragGesture(minimumDistance: 8)
            .updating($isDragging) { _, dragging, _ in
              dragging = true
            }
            .onChanged { g in
              onInteraction()
              let start = dragStartValue ?? value
              if dragStartValue == nil {
                dragStartValue = start
              }
              let delta = Double(-CGFloat(g.translation.height) / trackHeight)
              let next = min(max(start + delta, 0), 1)
              guard liveValue != next else { return }
              liveValue = next
              liveCommit.submit(next, apply: onLiveChange)
            }
        )
        .onChange(of: isDragging) { _, dragging in
          if !dragging { finishDrag() }
        }
    }
    .frame(width: trackWidth, height: trackHeight)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
    )
    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(accessibilityValueFormat(displayValue))
    .accessibilityAdjustableAction { direction in
      onInteraction()
      let step = 0.05
      switch direction {
      case .increment:
        value = min(1, value + step)
      case .decrement:
        value = max(0, value - step)
      @unknown default:
        break
      }
    }
  }
}

// MARK: - Per-frame commit

/// Hands a drag's newest value to the system at most once per display frame. Touch
/// moves can arrive faster than the display refreshes, and neither the screen nor the
/// volume needs more than one write per frame.
///
/// The display link retains its target, so it stops itself on the first frame with
/// nothing pending: a slider that goes away mid-drag cannot leave it running.
private final class PlayerCCSliderFrameCommit: NSObject, ObservableObject {
  private var pending: (value: Double, apply: (Double) -> Void)?
  private var displayLink: CADisplayLink?

  func submit(_ value: Double, apply: @escaping (Double) -> Void) {
    pending = (value, apply)
    guard displayLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  /// Drops the pending value; the caller commits the final one itself.
  func cancel() {
    pending = nil
    stop()
  }

  @objc private func tick() {
    guard let next = pending else {
      stop()
      return
    }
    pending = nil
    next.apply(next.value)
  }

  private func stop() {
    displayLink?.invalidate()
    displayLink = nil
  }
}
