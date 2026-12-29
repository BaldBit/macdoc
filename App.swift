// MacDoc: a window and a menu bar icon that show free space and memory
// swap, and clean the caches that keep filling this Mac.
// Build and install with ./build.sh

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAtLogin = false
    /// Opens the main window; set once the window has been shown.
    @MainActor static var openMainWindow: (() -> Void)?

    /// Opening MacDoc again (from Applications, Spotlight or the Dock) brings the window back,
    /// which matters when the menu bar item is turned off in Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                AppDelegate.openMainWindow?()
            }
        }
        return true
    }

    /// Closing the window never quits MacDoc, even with the menu bar item turned off:
    /// automatic cleaning and the low-space warnings keep running in the background.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppUseTracker.shared.start()
        _ = Updates.shared   // starts the daily update check
        BluetoothMonitor.shared.start()
        SystemStats.shared.start()
        Recorder.shared.update()
        ClipboardPopup.shared.update()
        if launchedAtLogin {
            // Starting at login shouldn't pop a window; the menu bar icon opens it.
            DispatchQueue.main.async {
                NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true }.forEach { $0.close() }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct MacDocApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    @AppStorage("menuBar") private var menuBar = true

    var body: some Scene {
        Window("MacDoc", id: "main") {
            MainWindow(model: model).themed()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 880)

        MenuBarExtra(isInserted: $menuBar) {
            MenuPanel(model: model).themed()
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

// Follows the live readings on its own, so a new reading redraws only the menu
// bar icon. Watched from MacDocApp, each one laid out the main window again, even closed.
struct MenuBarLabel: View {
    @ObservedObject var model: Model
    @ObservedObject private var stats = SystemStats.shared
    // What the menu bar shows, set in Settings (defaults registered in Model).
    @AppStorage("menuBarCPU") private var showCPU = false
    @AppStorage("menuBarMemory") private var showMemory = true
    @AppStorage("menuBarDisk") private var showDisk = true
    @AppStorage("menuBarVPN") private var showVPN = true
    @AppStorage("menuBarValues") private var showValues = true

    var body: some View {
        Image(nsImage: menuBarImage(model: model, stats: stats, choice: MenuBarChoice(
            cpu: showCPU, memory: showMemory, disk: showDisk, vpn: showVPN, values: showValues)))
    }
}
