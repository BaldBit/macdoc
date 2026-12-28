import Combine
import Sparkle
import SwiftUI

/// Updates come through Sparkle. Once a day (unless turned off in Settings) it reads the
/// update list attached to the latest GitHub release. When a newer MacDoc is there it shows
/// what's new, then downloads it, checks it was signed with this project's update key and
/// certificate, replaces the app and reopens it. Nothing else is sent anywhere.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    private let controller: SPUStandardUpdaterController
    private let listener = Listener()
    @Published private(set) var canCheck = false
    /// The version waiting to be installed, found by the daily check. Shown as a red dot on the gear.
    @Published fileprivate(set) var available: String?
    @Published var automatic: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = automatic }
    }

    private init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: listener, userDriverDelegate: listener)
        automatic = controller.updater.automaticallyChecksForUpdates
        controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
    }

    var lastChecked: Date? { controller.updater.lastUpdateCheckDate }

    func checkNow() {
        // The window may be behind other apps; bring MacDoc forward so Sparkle's window shows.
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

/// The version people see in Finder, for example "1.0.2".
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

/// Hears what Sparkle finds. The daily check doesn't pop up a window over whatever you're
/// doing; it puts a red dot on the Settings gear, and Update (or Check now) shows it.
private final class Listener: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private func set(_ version: String?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { Updates.shared.available = version } }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { set(item.displayVersionString) }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { set(nil) }
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { set(nil) }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }
}
