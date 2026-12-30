// Sheets lie over everything in their window. The card that drops down has its own one above them, just as high as the card, so that the rest can be touched.
import SwiftUI
import UIKit

@MainActor
final class DropWindow {
    static let shared = DropWindow()
    private var window: UIWindow?
    private var leaving: Task<Void, Never>?

    func show(_ on: Bool, _ theme: Theme) {
        leaving?.cancel()
        guard on else {
            leaving = Task { try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled { window?.isHidden = true } }
            return
        }
        if window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let new = UIWindow(windowScene: scene)
            new.windowLevel = .statusBar - 1
            new.backgroundColor = .clear
            new.overrideUserInterfaceStyle = .dark
            let host = UIHostingController(rootView: DropHost { [weak self] in self?.fit($0) }.environment(sharedStore).environment(\.theme, theme))
            host.view.backgroundColor = .clear
            new.rootViewController = host
            window = new
            fit(200)
        }
        window?.isHidden = false
    }

    private func fit(_ height: CGFloat) {
        guard let window, let scene = window.windowScene else { return }
        window.frame = CGRect(x: 0, y: 0, width: scene.effectiveGeometry.coordinateSpace.bounds.width, height: window.safeAreaInsets.top + height + 12)
    }
}
