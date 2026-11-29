import Observation
import UIKit

/// Whether the app can be seen.
///
/// On iOS this follows the app being active. On the Mac a Catalyst scene stays active while
/// another app is in front and even while its window is covered, minimised or on a display
/// that sleeps, so live video and refreshing pictures kept running where nobody saw them.
/// There it follows whether any part of the window is on screen, whichever app is in front:
/// a window on a second screen or beside another app keeps playing.
///
/// A window that goes out of sight on the Mac counts as hidden only after a while, so a quick
/// switch to another Space and back, or a window dragged over it for a moment, does not stop
/// and restart anything.
@Observable @MainActor
final class AppVisibility {
    static let shared = AppVisibility()

    /// Some part of the app's window can be seen. Video and refreshing pictures run only then.
    /// On the Mac it turns false once the window has been out of sight for `hideDelay`.
    var isVisible: Bool { Self.isMac ? onScreen : active }
    /// Mac: the window has been out of sight for `longHideDelay`. The activity feed closes then
    /// and everything refreshes when it is back; a shorter absence keeps the feed and its data.
    private(set) var hiddenLong = false

    private static let isMac = ProcessInfo.processInfo.isMacCatalystApp
    private static let hideDelay: Duration = .seconds(10)
    private static let longHideDelay: Duration = .seconds(60)
    private var active = UIApplication.shared.applicationState == .active
    private var onScreen = true
    private var hiding: Task<Void, Never>?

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
    ///
    /// Not a documented route: Catalyst does not wrap NSApplication, so the class, its
    /// notification and the property are read by name (NSClassFromString and key-value coding).
    /// A macOS update could rename or hide them. Then the guard below fails (it asks first, as
    /// key-value coding on a missing key raises instead of returning nil) and `onScreen` stays
    /// true: everything keeps running as before this check, nothing stops by mistake.
    /// The documented alternative is an AppKit bundle loaded by the app, which is a lot of
    /// machinery for one flag; UIScene's activationState does not change when a Catalyst window
    /// is covered by another one, so it cannot stand in.
    private func readOcclusion() {
        guard let type = NSClassFromString("NSApplication") as? NSObject.Type,
              type.responds(to: NSSelectorFromString("sharedApplication")),
              let app = type.value(forKey: "sharedApplication") as? NSObject,
              app.responds(to: NSSelectorFromString("occlusionState")),
              let state = app.value(forKey: "occlusionState") as? UInt
        else { return }
        setOnScreen(state & (1 << 1) != 0)
    }

    /// Back in sight at once; out of sight only after the delays above.
    private func setOnScreen(_ seen: Bool) {
        if seen {
            hiding?.cancel()
            hiding = nil
            onScreen = true
            hiddenLong = false
        } else if hiding == nil && onScreen {
            hiding = Task { [weak self] in
                try? await Task.sleep(for: Self.hideDelay)
                guard let self, !Task.isCancelled else { return }
                self.onScreen = false
                try? await Task.sleep(for: Self.longHideDelay - Self.hideDelay)
                guard !Task.isCancelled else { return }
                self.hiddenLong = true
            }
        }
    }
}
