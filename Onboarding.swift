// The welcome screen shown on first launch: the permissions MacDoc needs,
// as steps that tick themselves off, so macOS never has to ask again later.

import AppKit
import Combine
import ServiceManagement
import SwiftUI

struct OnboardingView: View {
    @Environment(\.palette) private var palette
    @ObservedObject var model: Model
    let finish: () -> Void
    @AppStorage("autoClean") private var autoClean = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var openedSettings = false
    @State private var appeared = false
    private let poll = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    @ObservedObject private var bt = BluetoothMonitor.shared
    let stepCount = 4
    var doneCount: Int { [model.hasFullDiskAccess, openAtLogin, autoClean, bt.bluetoothAllowed].filter { $0 }.count }

    var body: some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            glow
            ScrollView {
                VStack(spacing: 22) {
                    header
                    progress
                    VStack(spacing: 14) {
                        fullDiskAccessStep.stepAppear(appeared, delay: 0.1)
                        loginStep.stepAppear(appeared, delay: 0.2)
                        autoCleanStep.stepAppear(appeared, delay: 0.3)
                        bluetoothStep.stepAppear(appeared, delay: 0.4)
                    }
                    footer.stepAppear(appeared, delay: 0.5)
                }
                .frame(maxWidth: 640)
                .padding(.vertical, 36).padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            }.themedScroll()
        }
        .onAppear { withAnimation(.spring(duration: 0.8)) { appeared = true } }
        .onReceive(poll) { _ in
            if checkFullDiskAccess() != model.hasFullDiskAccess {
                withAnimation(.spring(duration: 0.6, bounce: 0.4)) { model.refreshQuick() }
            }
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    var glow: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { gc, size in
                for (i, color) in (palette.colors + [.pink]).enumerated() {
                    let angle = t / (6 + Double(i) * 2) + Double(i) * 2.1
                    let center = CGPoint(x: size.width * (0.5 + 0.32 * cos(angle)), y: size.height * (0.35 + 0.22 * sin(angle * 1.3)))
                    let r = min(size.width, size.height) * 0.45
                    gc.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                            with: .radialGradient(Gradient(colors: [color.opacity(0.22), .clear]), center: center, startRadius: 0, endRadius: r))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    var header: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 104, height: 104)
                .shadow(color: palette.accent.opacity(0.6), radius: 24)
                .scaleEffect(appeared ? 1 : 0.6)
                .opacity(appeared ? 1 : 0)
            Text("Welcome to MacDoc").font(.system(size: 30, weight: .bold, design: .rounded))
            Text("A few quick steps, once. After this macOS won't keep asking, and MacDoc can look after your space by itself.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var progress: some View {
        VStack(spacing: 6) {
            GlowBar(value: Double(doneCount) / Double(stepCount), tint: doneCount == stepCount ? .green : palette.accent, height: 8)
            Text(doneCount == stepCount ? "All set" : "\(doneCount) of \(stepCount) done")
                .font(.caption.bold()).foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: 320)
        .animation(.spring(duration: 0.6), value: doneCount)
    }

    // MARK: Steps

    var fullDiskAccessStep: some View {
        StepCard(number: 1, done: model.hasFullDiskAccess, tint: .orange, symbol: "lock.shield.fill",
                 title: "Let MacDoc see every folder",
                 text: "macOS guards folders like Downloads, Documents, the Trash, Music and other apps' data, and asks about each one separately. Full Disk Access is one switch that covers them all, so there are no more pop-ups. MacDoc only measures sizes; it never reads what's inside your files.") {
            if model.hasFullDiskAccess {
                Label("Full Disk Access is on", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.callout.bold())
            } else {
                HStack(alignment: .center, spacing: 14) {
                    if !accessNeedsReview && inApplications { DragAppTile() }
                    VStack(alignment: .leading, spacing: 8) {
                        AccessSteps(steps: accessSteps(review: accessNeedsReview, inApplications: inApplications, canDrag: true))
                        if !inApplications { Button("Quit MacDoc") { NSApp.terminate(nil) }.buttonStyle(.borderedProminent).tint(.orange) }
                        else { HStack {
                            Button { openFullDiskAccessSettings(); withAnimation { openedSettings = true } } label: {
                                Label("Open Settings", systemImage: "gearshape.fill")
                            }
                            .buttonStyle(.borderedProminent).tint(.orange)
                            if openedSettings {
                                Button { relaunch() } label: { Label("Restart MacDoc", systemImage: "arrow.clockwise") }
                                    .help("macOS sometimes only applies the switch after a restart")
                                    .transition(.opacity)
                            }
                        } }
                        if openedSettings {
                            Text("This ticks itself when it's on. If it doesn't after a few seconds, click Restart MacDoc.")
                                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    var loginStep: some View {
        StepCard(number: 2, done: openAtLogin, tint: .blue, symbol: "power.circle.fill",
                 title: "Start with your Mac",
                 text: "MacDoc sits in the menu bar, shows your free space and warns you before the disk fills up. It uses almost no memory.") {
            Toggle("Open MacDoc when I log in", isOn: Binding(get: { openAtLogin }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    model.log("Couldn't change Open at login: \(error.localizedDescription)")
                }
                withAnimation(.spring(duration: 0.6, bounce: 0.4)) { openAtLogin = SMAppService.mainApp.status == .enabled }
            }))
            .toggleStyle(.macSwitch)
        }
    }

    var bluetoothStep: some View {
        StepCard(number: 4, done: bt.bluetoothAllowed, tint: .cyan, symbol: "dot.radiowaves.left.and.right",
                 title: "Battery levels of your devices",
                 text: "Many mice, keyboards and headphones share their battery level over Bluetooth. MacDoc only reads that level; it never connects to anything new.") {
            if bt.bluetoothAllowed {
                Label("Bluetooth is allowed", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.callout.bold())
            } else if bt.permissionDenied {
                Text("Bluetooth was turned off for MacDoc. Switch it on in System Settings → Privacy & Security → Bluetooth.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Button { bt.allowBluetooth() } label: { Label("Allow Bluetooth", systemImage: "dot.radiowaves.left.and.right") }
                    .buttonStyle(.borderedProminent).tint(.cyan)
            }
        }
    }

    var autoCleanStep: some View {
        StepCard(number: 3, done: autoClean, tint: .green, symbol: "sparkles",
                 title: "Clean up by itself",
                 text: "When free space drops under \(Int(autoCleanBelow / gb)) GB, MacDoc clears things that come back by themselves: caches, build leftovers and old logs. Never your documents. At most once a day.") {
            Toggle("Clean automatically when space runs low", isOn: $autoClean.animation(.spring(duration: 0.6, bounce: 0.4)))
                .toggleStyle(.macSwitch)
        }
    }

    var footer: some View {
        VStack(spacing: 8) {
            Button(action: finish) {
                Text(doneCount == stepCount ? "Start using MacDoc" : "Continue")
                    .font(.headline).frame(minWidth: 240).padding(.vertical, 4)
            }
            .buttonStyle(PrimaryButtonStyle(colors: doneCount == stepCount ? [.green, .teal] : nil, large: true))
            .keyboardShortcut(.defaultAction)
            if !model.hasFullDiskAccess {
                Text("You can skip Full Disk Access: protected folders are then left out, without pop-ups. The orange card in the app brings you back here.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
    }
}

/// One step: a number that turns into a tick when it's done.
struct StepCard<Content: View>: View {
    let number: Int
    let done: Bool
    let tint: Color
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle().fill(done ? Color.green : tint.opacity(0.18)).frame(width: 40, height: 40)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 18, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Text("\(number)").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(tint)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .shadow(color: done ? .green.opacity(0.6) : .clear, radius: 10)
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: symbol).font(.title3.bold()).foregroundStyle(done ? .primary : tint)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(.white.opacity(done ? 0.07 : 0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(done ? Color.green.opacity(0.5) : .white.opacity(0.1), lineWidth: done ? 1.5 : 1))
        .animation(.spring(duration: 0.6, bounce: 0.4), value: done)
    }
}

/// Since 27.3 macOS no longer lists apps by itself or lets you drag them in, opens Privacy & Security
/// instead of the list, and asks you to review what the permission allows.
let accessNeedsReview = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))

/// macOS runs a downloaded app from a hidden temporary folder until it's moved, and doesn't list apps running
/// from there under Full Disk Access.
func isInApplications(_ path: String) -> Bool { path.contains("/Applications/") }
let inApplications = isInApplications(Bundle.main.bundlePath)

/// How to turn on Full Disk Access, as this version of macOS does it.
func accessSteps(review: Bool, inApplications: Bool, canDrag: Bool = false) -> [String] {
    if !inApplications {
        return ["MacDoc isn't in your Applications folder yet, so macOS may not list it. Click **Quit MacDoc**.",
                "In Finder, drag **MacDoc** from Downloads into **Applications**.",
                "Open it from Applications. The next steps appear here."]
    }
    return review ? ["Click **Open Settings** below. In the left sidebar, **Privacy & Security** should be selected; if not, click it.",
              "On the right side, scroll down and click **Full Disk Access**. A list of apps opens.",
              "Scroll to the end of that list, click the small **+** under it, pick **MacDoc** in Applications and click **Add**.",
              "macOS suggests choosing folders. Click **Bypass System Protections** instead.",
              "Click each red **OK**, then **Turn On Full Disk Access**, and enter your password.",
              "If macOS closes MacDoc, open it again."]
           : ["Click **Open Settings** below. The page that opens should be titled **Full Disk Access**.",
              "On another page? Click **Privacy & Security** in the left sidebar, then **Full Disk Access** on the right side.",
              "The right side now shows a list of apps. Find **MacDoc** there and turn on its switch.",
              "MacDoc isn't in that list? " + (canDrag ? "Drag the MacDoc tile into it, or scroll" : "Scroll") + " to the end of the list, click the small **+** and pick **MacDoc** in Applications.",
              "Come back and click **Restart MacDoc** if this is still here. Was its switch already on? Select MacDoc in the list, click **−** at the bottom, then add it again."]
}

struct AccessSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.orange).frame(width: 18, height: 18)
                        .background(.orange.opacity(0.16), in: Circle())
                    Text(LocalizedStringKey(step)).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if accessNeedsReview && inApplications {
                Text("macOS lists everything an app with this permission could do. MacDoc uses it to measure sizes and to clean what you allow. It's optional.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// How to turn on Full Disk Access, with a picture of the page to look for. Closes itself once it's on.
struct AccessSheet: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(inApplications ? "Turn on Full Disk Access" : "Move MacDoc to Applications first").font(.title3.bold())
                Text("macOS guards some folders and asks about each one. This one permission covers them all.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if inApplications { SettingsPicture(review: accessNeedsReview) } else { MovePicture() }
            AccessSteps(steps: accessSteps(review: accessNeedsReview, inApplications: inApplications))
            HStack {
                Button("Show setup steps") { dismiss(); UserDefaults.standard.set(false, forKey: "onboarded") }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if inApplications {
                    Button("Restart MacDoc") { relaunch() }
                    Button("Open Settings") { openFullDiskAccessSettings() }.buttonStyle(PrimaryButtonStyle(colors: [.orange, .red]))
                } else {
                    Button("Quit MacDoc") { NSApp.terminate(nil) }.buttonStyle(PrimaryButtonStyle(colors: [.orange, .red]))
                }
            }
        }
        .padding(22)
        .frame(width: 600)
        .background(Backdrop())
        .task {
            while !Task.isCancelled, !model.hasFullDiskAccess {
                try? await Task.sleep(for: .seconds(2))
                if checkFullDiskAccess() != model.hasFullDiskAccess { model.refreshQuick() }
            }
            if model.hasFullDiskAccess { dismiss() }
        }
    }
}

/// A drawing of the Full Disk Access page. The numbers are those of the steps under it.
struct SettingsPicture: View {
    let review: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 8, height: 8) }
                }
                .padding(.bottom, 4)
                side("General", "gearshape.fill", .gray)
                side("Appearance", "circle.lefthalf.filled", .black)
                side("Lock Screen", "lock.fill", .black)
                side("Privacy & Security", "hand.raised.fill", .blue, on: true).overlay(alignment: .trailing) { badge(review ? 1 : 2).offset(x: 9) }
                side("Users & Groups", "person.2.fill", .blue)
                Spacer(minLength: 0)
            }
            .padding(12).frame(width: 178).background(.white.opacity(0.05))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left").font(.caption.bold()).foregroundStyle(.secondary)
                    Text("Full Disk Access").font(.callout.bold())
                    badge(review ? 2 : 1)
                }
                VStack(spacing: 0) {
                    row("Another app", on: false)
                    Divider()
                    if !review {
                        row("MacDoc", on: true, icon: true).background(.orange.opacity(0.16)).overlay(alignment: .trailing) { badge(3).offset(x: 9) }
                        Divider()
                    }
                    row("Another app", on: false)
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "plus").font(.caption.bold()).foregroundStyle(.orange).frame(width: 20, height: 18)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.orange, lineWidth: 1.5))
                        Image(systemName: "minus").font(.caption.bold()).foregroundStyle(.secondary)
                        badge(review ? 3 : 4)
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .frame(height: 196)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
        .environment(\.colorScheme, .dark)
        .accessibilityElement()
        .accessibilityLabel(review ? "Drawing of System Settings: Privacy & Security in the left sidebar, Full Disk Access on the right, with a small plus button under the list of apps."
                                   : "Drawing of System Settings: Privacy & Security in the left sidebar, and MacDoc with its switch on in the list of apps on the right.")
    }

    func side(_ name: String, _ symbol: String, _ color: Color, on: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(.white).frame(width: 17, height: 17)
                .background(color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(name).font(.caption).foregroundStyle(on ? .white : .secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(on ? Color.blue : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    func row(_ name: String, on: Bool, icon: Bool = false) -> some View {
        HStack(spacing: 8) {
            if icon { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 18, height: 18) }
            else { RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.15)).frame(width: 18, height: 18) }
            Text(name).font(.caption.weight(icon ? .bold : .regular)).foregroundStyle(icon ? .primary : .secondary)
            Spacer()
            Capsule().fill(on ? Color.blue : .white.opacity(0.18)).frame(width: 28, height: 15)
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                .padding(.trailing, 12)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    func badge(_ n: Int) -> some View {
        Text("\(n)").font(.caption2.bold()).foregroundStyle(.black).frame(width: 18, height: 18).background(.orange, in: Circle())
    }
}

/// MacDoc on its way into the Applications folder.
struct MovePicture: View {
    var body: some View {
        HStack(spacing: 26) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                Text("MacDoc").font(.caption.bold())
            }
            Image(systemName: "arrow.right").font(.title.bold()).foregroundStyle(.orange)
            VStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications")).resizable().frame(width: 60, height: 60)
                Text("Applications").font(.caption.bold())
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Drag MacDoc into the Applications folder")
    }
}

/// The app itself, ready to be dragged into the Full Disk Access list.
struct DragAppTile: View {
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 58, height: 58)
            Text("MacDoc").font(.caption.bold())
            Label("Drag me", systemImage: "hand.draw.fill").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.white.opacity(hovering ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(.orange.opacity(0.7)))
        .scaleEffect(hovering ? 1.05 : 1)
        .animation(.spring(duration: 0.3), value: hovering)
        .onHover { hovering = $0 }
        .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
        .help("Drag this into the Full Disk Access list in System Settings")
    }
}

extension View {
    func stepAppear(_ shown: Bool, delay: Double) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 16)
            .animation(.spring(duration: 0.7).delay(delay), value: shown)
    }
}
