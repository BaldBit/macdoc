// Keep awake: stops the Mac sleeping and the screen switching off while it's on.
// Uses the same request a video player makes, so macOS undoes it if MacDoc quits.

import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    @Published private(set) var isOn = false
    private var assertion: IOPMAssertionID = 0

    func toggle() { isOn ? turnOff() : turnOn() }

    func turnOn() {
        guard !isOn else { return }
        // Keeps the screen on, which also keeps the Mac from going to sleep on its own.
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "MacDoc: Keep awake is on" as CFString, &assertion)
        if result == kIOReturnSuccess { withAnimation(.spring(duration: 0.4)) { isOn = true } }
    }

    func turnOff() {
        guard isOn else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
        withAnimation(.spring(duration: 0.4)) { isOn = false }
    }
}

/// A switch-like button: a coffee cup that fills when Keep awake is on.
struct KeepAwakeButton: View {
    @ObservedObject private var awake = KeepAwake.shared
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                .symbolEffect(.bounce, value: awake.isOn)
                .foregroundStyle(awake.isOn ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep awake").font(compact ? .callout.weight(.semibold) : .caption.weight(.semibold))
                if compact {
                    Text(awake.isOn ? "Mac and screen stay on" : "Mac sleeps as usual").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if compact { Spacer() }
            Toggle("Keep awake", isOn: Binding(get: { awake.isOn }, set: { $0 ? awake.turnOn() : awake.turnOff() }))
                .toggleStyle(.switch).labelsHidden()
                .controlSize(compact ? .small : .mini)
                .tint(.orange)
        }
        .padding(.leading, compact ? 0 : 10).padding(.trailing, compact ? 0 : 6).padding(.vertical, compact ? 0 : 4)
        .background(compact ? .clear : (awake.isOn ? Color.orange : Color.gray).opacity(0.14), in: Capsule())
        .contentShape(Rectangle())
        .onTapGesture { awake.toggle() }
        .help(awake.isOn ? "Turn off to let the Mac and screen sleep again" : "Stop the Mac sleeping and the screen switching off")
    }
}
