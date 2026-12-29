// How to make memory-hungry apps use less, with each app's own settings. macOS can't limit
// one app's memory, so these are steps for you to follow; MacDoc doesn't change them itself.

import AppKit
import SwiftUI

/// Steps by bundle identifier. Setting names as of December 2026; check them when apps change.
private let memorySteps: [String: [String]] = [
    "com.docker.docker": [
        "Settings → Resources → Advanced → Memory limit: lower it, but keep at least 4 GB. Applying it restarts Docker, so containers go offline for a moment.",
        "Settings → Resources → Resource Saver: keep it on, so Docker gives memory back while no containers run.",
    ],
    "com.microsoft.VSCode": [
        "Press ⇧⌘P and run “Developer: Open Process Explorer” to see which extensions use the most. Disable the ones you don't need.",
        "Settings → search for js/ts.tsserver.maxMemory (normally 3072 MB) and lower it. If TypeScript then stops or restarts in a big project, raise it again.",
        "Open the folder you're working on instead of a whole workspace.",
    ],
    "com.microsoft.edgemac": [
        "Settings → System and performance → Performance: turn on sleeping tabs and choose a short time.",
    ],
    "com.google.Chrome": [
        "Settings → Performance: turn on Memory Saver. Maximum puts unused tabs to sleep soonest.",
    ],
]

struct MemoryTip: Identifiable {
    let app: AppUsage
    let steps: [String]
    var id: String { app.id }
}

/// Tips for the apps that use at least 1 GB and have a setting for it, biggest first.
func memoryTips(_ apps: [AppUsage], bundleID: (String) -> String? = { Bundle(path: $0)?.bundleIdentifier }) -> [MemoryTip] {
    apps.filter { $0.isApp && $0.memory >= 1_000_000_000 }
        .sorted { $0.memory > $1.memory }
        .compactMap { app in bundleID(app.id).flatMap { memorySteps[$0] }.map { MemoryTip(app: app, steps: $0) } }
}

struct MemoryTipList: View {
    let tips: [MemoryTip]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(tips) { tip in
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: tip.app.icon).resizable().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tip.app.name).font(.headline)
                        ForEach(tip.steps, id: \.self) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•")
                                Text(step).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10).padding(.horizontal, 14)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}
