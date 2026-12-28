// MacDoc: a window and a menu bar icon that show free space and memory
// swap, and clean the caches that keep filling this Mac.
// Build and install with ./build.sh

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppUseTracker.shared.start()
        _ = Updates.shared   // starts the daily update check
        BluetoothMonitor.shared.start()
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

    var body: some Scene {
        Window("MacDoc", id: "main") {
            MainWindow(model: model).themed()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 880)

        MenuBarExtra {
            MenuPanel(model: model).themed()
        } label: {
            Image(nsImage: menuBarImage(
                symbol: model.isCleaning ? "sparkles" : model.lowSpace ? "exclamationmark.triangle.fill" : "internaldrive",
                text: model.total > 0 ? "\(model.free / gb) GB" : "",
                vpn: model.vpnConnected))
        }
        .menuBarExtraStyle(.window)
    }
}
