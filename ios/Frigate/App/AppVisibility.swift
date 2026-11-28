import Observation
import UIKit

/// Whether the app can be seen, and whether it is the app in front.
///
/// On iOS this follows the app being active. On the Mac a Catalyst scene stays active while
/// another app is in front and even while its window is covered, minimised or on a display
/// that sleeps, so live video and refreshing pictures kept running where nobody saw them.
/// AppKit tells both through notifications that Catalyst does not wrap; they are read by name.
@Observable @MainActor
final class AppVisibility {
    static let shared = AppVisibility()

    /// The app is active and some part of its window is on screen. Video and refreshing
    /// pictures run only then.
    var isVisible: Bool { active && onScreen }
    /// Tender is the app in front. Always true on iOS while it is active.
    private(set) var frontmost = true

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
        guard ProcessInfo.processInfo.isMacCatalystApp else { return }
        for (name, front) in [("NSApplicationDidBecomeActiveNotification", true), ("NSApplicationDidResignActiveNotification", false)] {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppVisibility.shared.frontmost = front }
            }
        }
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
