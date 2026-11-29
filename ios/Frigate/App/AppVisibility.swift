import Observation
import UIKit

/// Whether the app can be seen.
///
/// On iOS this follows the app being active. On the Mac a Catalyst scene stays active while
/// another app is in front and even while its window is covered, minimised or on a display
/// that sleeps, so live video and refreshing pictures kept running where nobody saw them.
/// There it follows whether any part of the window is on screen, whichever app is in front:
/// a window on a second screen or beside another app keeps playing.
@Observable @MainActor
final class AppVisibility {
    static let shared = AppVisibility()

    /// Some part of the app's window can be seen. Video and refreshing pictures run only then.
    var isVisible: Bool { Self.isMac ? onScreen : active }

    private static let isMac = ProcessInfo.processInfo.isMacCatalystApp
    private var active = UIApplication.shared.applicationState == .active
    private var onScreen = true

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppVisibility.shared.active = true }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppVisibility.shared.active = false }
        }
        guard Self.isMac else { return }
        center.addObserver(forName: Notification.Name("NSApplicationDidChangeOcclusionStateNotification"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppVisibility.shared.readOcclusion() }
        }
        readOcclusion()
    }

    /// `NSApplication.occlusionState` has `NSApplicationOcclusionStateVisible` (1 << 1) while any
    /// part of any of its windows can be seen.
    private func readOcclusion() {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let state = app.value(forKey: "occlusionState") as? UInt
        else { return }
        onScreen = state & (1 << 1) != 0
    }
}
