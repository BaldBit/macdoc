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
    @Published private(set) var canCheck = false
    @Published var automatic: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = automatic }
    }

    private init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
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
