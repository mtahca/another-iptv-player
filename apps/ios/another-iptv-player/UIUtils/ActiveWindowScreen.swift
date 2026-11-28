import UIKit

/// Resolves the active `UIScreen` from the foreground `UIWindowScene` rather than
/// deprecated `UIScreen.main`. Required on dual-display / foldable devices (such as
/// iPhone Duo) and multi-scene iPadOS where `UIScreen.main` can point to a different
/// display than the window currently on screen.
enum ActiveWindowScreen {
  static var current: UIScreen? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let activeScene =
      scenes.first(where: {
        $0.activationState == .foregroundActive && $0.windows.contains(where: \.isKeyWindow)
      })
      ?? scenes.first(where: { $0.activationState == .foregroundActive })
      ?? scenes.first(where: { $0.activationState == .foregroundInactive })
      ?? scenes.first
    if let screen = activeScene?.screen {
      return screen
    }
    return UIApplication.shared.openSessions
      .compactMap { ($0.scene as? UIWindowScene)?.screen }
      .first
  }

  static var bounds: CGRect {
    current?.bounds ?? CGRect(x: 0, y: 0, width: 393, height: 852)
  }

  static var scale: CGFloat {
    current?.scale ?? 2
  }
}
