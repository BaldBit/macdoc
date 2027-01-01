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

/// Keep awake with its switch: a coffee cup that fills when it's on.
struct KeepAwakeButton: View {
    /// Not in a card that says it already.
    var titled = true
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        HStack(spacing: Gap.small) {
            if titled {
                Image(systemName: awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer").font(.symbol)
                    .symbolEffect(.bounce, value: awake.isOn)
                    .foregroundStyle(awake.isOn ? .orange : .secondary).frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                if titled { Text("Keep awake").font(.strong) }
                Text(awake.isOn ? "Mac and screen stay on" : "Mac sleeps as usual").font(titled ? .note : .text).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Keep awake", isOn: Binding(get: { awake.isOn }, set: { $0 ? awake.turnOn() : awake.turnOff() }))
                .toggleStyle(.macSwitch).labelsHidden()
                .tint(.orange)
        }
        .contentShape(Rectangle())
        .onTapGesture { awake.toggle() }
        .help(awake.isOn ? "Turn off to let the Mac and screen sleep again" : "Stop the Mac sleeping and the screen switching off")
    }
}
