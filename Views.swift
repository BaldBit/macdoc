// The MacDoc window, the menu bar panel and their animated pieces.

import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Shared pieces

let backdrop = LinearGradient(
    colors: [Color(red: 0.07, green: 0.08, blue: 0.16), Color(red: 0.13, green: 0.07, blue: 0.20)],
    startPoint: .topLeading, endPoint: .bottomTrailing)

struct Panel: ViewModifier {
    var highlight: Color? = nil
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder((highlight ?? .white).opacity(highlight == nil ? 0.08 : 0.6), lineWidth: 1))
    }
}

extension View {
    func panel(highlight: Color? = nil) -> some View { modifier(Panel(highlight: highlight)) }
}

func gbText(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / Double(gb)) }

/// A number that rolls to its new value.
struct RollingGB: View {
    let bytes: Int64
    var font: Font = .system(size: 44, weight: .bold, design: .rounded)
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(gbText(bytes))
                .font(font)
                .contentTransition(.numericText(value: Double(bytes)))
                .animation(.snappy, value: gbText(bytes))
            Text("GB").font(.headline).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }
}

/// The disk ring: fills from empty on appear, then springs to new values.
struct Ring: View {
    let value: Double
    let tint: Color
    var lineWidth: CGFloat = 18
    @State private var shown = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: shown)
                // The gradient starts and ends on the same shade, so the rounded start cap
                // (which pokes back past 12 o'clock) doesn't show a hard colour edge.
                .stroke(AngularGradient(colors: [tint.opacity(0.6), tint, tint.opacity(0.6)], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.6), radius: 10)
        }
        .onAppear { withAnimation(.spring(duration: 1.4, bounce: 0.2).delay(0.1)) { shown = value } }
        // Only visible changes animate: live values change a little every few seconds, and
        // each animation frame re-lays out the whole window.
        .onChange(of: value) { _, v in
            if abs(v - shown) >= 0.02 { withAnimation(.spring(duration: 1)) { shown = v } } else { shown = v }
        }
    }
}

/// A bar that sweeps while a step has no measurable progress.
struct Shimmer: View {
    let tint: Color
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.08))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0), tint, tint.opacity(0)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * 0.4)
                        .offset(x: phase * geo.size.width)
                }
                .clipShape(Capsule())
        }
        .frame(height: 6)
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 } }
    }
}

/// A progress bar with a glowing gradient fill.
struct GlowBar: View {
    let value: Double
    let tint: Color
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: value <= 0 ? 0 : max(height, geo.size.width * min(value, 1)))
                    .shadow(color: tint.opacity(0.7), radius: 6)
            }
        }
        .frame(height: height)
        .animation(.spring(duration: 0.6), value: (value * 50).rounded())   // only changes of 2% or more animate
    }
}

/// A short burst of falling confetti, played once.
struct Confetti: View {
    struct Piece { let x, vx, vy, spin, size: Double; let color: Color }
    @State private var start = Date()
    private let pieces: [Piece] = (0..<120).map { _ in
        Piece(x: .random(in: 0.3...0.7), vx: .random(in: -0.5...0.5), vy: .random(in: -1.3 ... -0.6),
              spin: .random(in: -8...8), size: .random(in: 5...10),
              color: [.pink, .yellow, .green, .cyan, .purple, .orange].randomElement()!)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(start)
                guard t < 3.5 else { return }
                for p in pieces {
                    let x = (p.x + p.vx * t * 0.5) * size.width
                    let y = size.height * 0.45 + (p.vy * t + 0.9 * t * t) * size.height * 0.5
                    var piece = ctx
                    piece.opacity = max(0, 1 - t / 3.5)
                    piece.translateBy(x: x, y: y)
                    piece.rotate(by: .radians(p.spin * t))
                    piece.fill(Path(CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)), with: .color(p.color))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Main window

enum Tab: String, CaseIterable {
    case overview = "Overview", storage = "Clean Up", space = "Disk Space", memory = "Apps & Memory"
    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .storage: return "sparkles"
        case .space: return "chart.bar.xaxis"
        case .memory: return "memorychip.fill"
        }
    }
}

struct MainWindow: View {
    @ObservedObject var model: Model
    @StateObject private var monitor = ProcessMonitor()
    @StateObject private var space = SpaceModel()
    @StateObject private var sys = SystemMonitor()
    @State private var tab: Tab = .overview
    /// Whether the last switch went to a tab further right (content slides in from the right).
    @State private var forward = true
    @State private var appeared = false
    @State private var expanded: String?
    @AppStorage("onboarded") private var onboarded = false
    @Namespace private var tabSpace

    var body: some View {
        ZStack {
            backdrop.ignoresSafeArea()
            VStack(spacing: 0) {
                tabBar
                // Every tab enters the same way: a short slide from the side you're heading
                // towards, with a fade; the old one leaves the opposite way.
                ZStack {
                    tabContent
                        .id(tab)
                        .transition(.asymmetric(
                            insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity),
                            removal: .offset(x: forward ? -36 : 36).combined(with: .opacity)))
                }
                .clipped()
            }
            .blur(radius: model.run == nil ? 0 : 6)

            if let run = model.run {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .transition(.opacity)
                RunPanel(model: model, run: run)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if !onboarded {
                OnboardingView(model: model) { withAnimation(.spring(duration: 0.6)) { onboarded = true } }
                    .transition(.opacity.combined(with: .scale(scale: 1.03)))
                    .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 940, minHeight: 680)
        .sheet(isPresented: $model.showConfirm) { ConfirmSheet(model: model) }
        .onAppear {
            // A Dock icon and a place in Cmd-Tab while the window is open, so it
            // can't get lost behind other apps (for example when Docker starts).
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            model.scanIfStale()
            withAnimation { appeared = true }
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Tabs

    @ViewBuilder var tabContent: some View {
        switch tab {
        case .overview:
            OverviewView(sys: sys, monitor: monitor, model: model, tab: Binding(get: { tab }, set: { select($0) }))
        case .storage:
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !model.hasFullDiskAccess { FullDiskAccessCard(model: model) }
                        hero
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 12)
                        if let advice = model.restartAdvice { restartBanner(advice) }
                        itemsSection
                        reviewSection
                        activity
                    }
                    .padding(24)
                }
                bottomBar
            }
        case .space:
            SpaceView(space: space, model: model)
                .onAppear { space.log = model.log }
        case .memory:
            ProcessesView(monitor: monitor, swapGB: model.swapGB)
        }
    }

    /// Switches tab. The direction is set first, on its own, so the tab that leaves
    /// already knows which way to go.
    func select(_ t: Tab) {
        guard t != tab else { return }
        let all = Tab.allCases
        forward = all.firstIndex(of: t)! > all.firstIndex(of: tab)!
        DispatchQueue.main.async {
            withAnimation(.spring(duration: 0.4, bounce: 0.1)) { tab = t }
        }
    }

    var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button {
                    select(t)
                } label: {
                    Label(t.rawValue, systemImage: t.symbol)
                        .font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .foregroundStyle(tab == t ? .white : .secondary)
                        .background {
                            if tab == t {
                                Capsule().fill(LinearGradient(colors: [.purple, .blue], startPoint: .leading, endPoint: .trailing))
                                    .matchedGeometryEffect(id: "tab", in: tabSpace)
                                    .shadow(color: .purple.opacity(0.5), radius: 8)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.white.opacity(0.06), in: Capsule())
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) { AppBadge().padding(.leading, 24) }
        .padding(.top, 30)   // clear of the window's traffic-light buttons
        .padding(.bottom, 4)
    }

    // MARK: Hero

    var hero: some View {
        heroTop.panel()
    }

    var heroTop: some View {
        HStack(spacing: 28) {
            ZStack {
                Ring(value: model.used, tint: model.healthColor)
                VStack(spacing: 2) {
                    RollingGB(bytes: model.free)
                    Text("free of \(formatBytes(model.total))").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 170, height: 170)
            .padding(10)

            VStack(alignment: .leading, spacing: 8) {
                Text(headline).font(.title2.bold())
                Text(subline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    var headline: String {
        model.free < warnBelow ? "You're running low on space" : model.free < 30 * gb ? "Space is getting tight" : "Your disk looks healthy"
    }

    var subline: String {
        model.scanning ? "Measuring what can be cleaned…"
            : "MacDoc found \(formatBytes(model.cleanable)) of caches and leftovers. Pick what to clean below; nothing is deleted until you confirm."
    }

    func restartBanner(_ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.title).foregroundStyle(.orange)
                .symbolEffect(.rotate, options: .repeat(.periodic(delay: 3)))
            VStack(alignment: .leading) {
                Text("Restart recommended").font(.headline)
                Text(text).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .panel(highlight: .orange)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Items

    var itemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What can be cleaned").font(.title3.bold())
                if model.scanning {
                    ProgressView().controlSize(.small).padding(.leading, 4)
                    Text("measuring").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select safe items") { withAnimation(.snappy) { model.selectSafe() } }
                Button("Select none") { withAnimation(.snappy) { model.selected = [] } }
                Button { model.refreshQuick(); model.scan() } label: { Label("Measure again", systemImage: "arrow.clockwise") }
                    .disabled(model.scanning)
            }
            .buttonStyle(.borderless)

            let biggest = max(items.map { model.sizes[$0.id]?.bytes ?? 0 }.max() ?? 1, 1)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    ItemCard(model: model, item: item, fraction: Double(model.sizes[item.id]?.bytes ?? 0) / Double(biggest),
                             expanded: expanded == item.id) {
                        withAnimation(.spring(duration: 0.4)) { expanded = expanded == item.id ? nil : item.id }
                    }
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 24)
                    .animation(.spring(duration: 0.6).delay(0.15 + Double(index) * 0.05), value: appeared)
                }
            }
        }
    }

    // MARK: Downloads and activity

    var reviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Review yourself").font(.title3.bold())
                Text("MacDoc never deletes these for you: they can hold things you want to keep.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(model.review) { spot in ReviewCard(model: model, spot: spot) }
            }
        }
    }

    var activity: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recent activity", systemImage: "list.bullet.rectangle.fill").font(.headline).foregroundStyle(.purple)
                Spacer()
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }.buttonStyle(.borderless)
            }
            if model.recent.isEmpty {
                Text("Nothing cleaned yet.").foregroundStyle(.secondary)
            }
            ForEach(model.recent, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    // MARK: Bottom bar

    var bottomBar: some View {
        HStack(spacing: 16) {
            AutoToggles(model: model)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(model.selectedItems.count) selected").font(.caption).foregroundStyle(.secondary)
                RollingGB(bytes: model.selectedBytes, font: .system(size: 22, weight: .bold, design: .rounded))
            }
            Button {
                model.showConfirm = true
            } label: {
                Label("Review & clean", systemImage: "sparkles")
                    .font(.headline)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(LinearGradient(colors: [.purple, .blue], startPoint: .leading, endPoint: .trailing),
                                in: Capsule())
                    .shadow(color: .purple.opacity(0.5), radius: 10)
            }
            .buttonStyle(.plain)
            .disabled(model.selectedItems.isEmpty || model.isCleaning)
            .opacity(model.selectedItems.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }
}

struct AutoToggles: View {
    @ObservedObject var model: Model
    @AppStorage("autoClean") private var autoClean = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Clean automatically when free space is under 20 GB", isOn: $autoClean)
            Toggle("Open at login", isOn: Binding(
                get: { openAtLogin },
                set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { model.log("Open at login failed: \(error.localizedDescription)") }
                    openAtLogin = SMAppService.mainApp.status == .enabled
                }))
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.caption)
    }
}

// MARK: - Item card

struct ItemCard: View {
    @ObservedObject var model: Model
    let item: Item
    let fraction: Double
    let expanded: Bool
    let onToggleDetails: () -> Void
    @State private var hovering = false

    var body: some View {
        let measured = model.sizes[item.id]
        let bytes = measured?.bytes ?? 0
        let isSelected = model.selected.contains(item.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol)
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(LinearGradient(colors: [item.tint, item.tint.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: item.tint.opacity(0.5), radius: hovering ? 10 : 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.headline)
                    HStack(spacing: 6) {
                        Text(item.safety.label)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(item.safety.color.opacity(0.2), in: Capsule())
                            .foregroundStyle(item.safety.color)
                        if !item.auto {
                            Text("Manual only").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if measured == nil {
                    ProgressView().controlSize(.small)
                } else {
                    if bytes == 0 {
                        Label("Nothing to clean", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(formatBytes(bytes))
                            .font(.system(.title3, design: .rounded).bold())
                            .contentTransition(.numericText())
                    }
                }
                Button { withAnimation(.snappy) { model.toggle(item.id) } } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? item.tint : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(bytes == 0)
                .help(isSelected ? "Don't clean this" : "Clean this")
            }

            GlowBar(value: fraction, tint: item.tint, height: 5)

            HStack {
                Text(measured?.note ?? item.removes)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(action: onToggleDetails) {
                    Label(expanded ? "Less" : "What gets deleted", systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    detail("trash.fill", "Deletes", item.removes, .red)
                    detail("arrow.uturn.forward.circle.fill", "Afterwards", item.after, .green)
                    if let details = measured?.details, !details.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(details, id: \.self) { line in
                                Label(line, systemImage: "folder").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .panel(highlight: isSelected ? item.tint : nil)
        .scaleEffect(hovering ? 1.01 : 1)
        .animation(.spring(duration: 0.3), value: hovering)
        .onHover { hovering = $0 }
    }

    func detail(_ symbol: String, _ title: String, _ text: String, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold())
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Review card

struct ReviewCard: View {
    @ObservedObject var model: Model
    let spot: ReviewSpot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: spot.symbol).font(.title3).foregroundStyle(spot.tint)
                    .frame(width: 34, height: 34)
                    .background(spot.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(spot.title).font(.headline)
                Spacer()
                if let bytes = spot.bytes {
                    Text(formatBytes(bytes)).font(.system(.headline, design: .rounded)).monospacedDigit()
                }
            }
            Text(spot.explain).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !spot.details.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(spot.details, id: \.self) { line in
                        Text("• " + line).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if !spot.files.isEmpty {
                VStack(spacing: 2) {
                    ForEach(spot.files) { file in ReviewFileRow(model: model, file: file) }
                }
            }
            HStack {
                if let path = spot.openPath {
                    Button(spot.id == "trash" ? "Open Trash" : "Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                }
                if spot.id == "trash" {
                    Button("Empty Trash…") { model.confirmEmptyTrash() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }
}

/// One file in a review card: its icon, name and size, and a Trash button.
struct ReviewFileRow: View {
    @ObservedObject var model: Model
    let file: ReviewFile
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 20, height: 20)
            Text(file.name).font(.caption).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(formatBytes(file.bytes)).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless).help("Show in Finder")
            Button { model.confirmTrash(file) } label: {
                Image(systemName: "trash").foregroundStyle(hovering ? .red : .secondary)
            }
            .buttonStyle(.borderless).help("Move to Trash…")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }
}

// MARK: - Confirm sheet

struct ConfirmSheet: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "trash.circle.fill").font(.system(size: 40)).foregroundStyle(.pink)
                    .symbolEffect(.bounce, options: .nonRepeating)
                VStack(alignment: .leading) {
                    Text("Ready to clean \(formatBytes(model.selectedBytes))?").font(.title2.bold())
                    Text("These are caches and leftovers. Your code, documents and photos are never touched.")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.selectedItems) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).font(.headline)
                                    Spacer()
                                    Text(formatBytes(model.sizes[item.id]?.bytes ?? 0)).font(.headline).monospacedDigit()
                                }
                                Text(item.removes).font(.caption).foregroundStyle(.secondary)
                                Text(item.after).font(.caption).foregroundStyle(item.safety == .safe ? .secondary : item.safety.color)
                                ForEach(model.sizes[item.id]?.details.prefix(6).map { $0 } ?? [], id: \.self) { line in
                                    Text("• " + line).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .padding(12)
                        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .frame(maxHeight: 360)

            HStack {
                Text("Docker's figure is from its last check, so the space you get back may differ a little.")
                    .font(.caption).foregroundStyle(.secondary)
                    .opacity(model.selected.contains("docker") ? 1 : 0)
                Spacer()
                Button("Cancel") { model.showConfirm = false }
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.clean(model.selectedItems, automatic: false)
                } label: {
                    Label("Clean \(model.selectedItems.count) item\(model.selectedItems.count == 1 ? "" : "s")", systemImage: "sparkles")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }
        }
        .padding(24)
        .frame(width: 620)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Cleaning progress

struct RunPanel: View {
    @ObservedObject var model: Model
    let run: CleanRun

    var freedSoFar: Int64 { max(model.free - run.startFree, 0) }

    var body: some View {
        VStack(spacing: 18) {
            if run.finished {
                summary
            } else {
                VStack(spacing: 6) {
                    Text(run.automatic ? "Cleaning automatically" : "Cleaning…").font(.title2.bold())
                    Text("Step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)")
                        .font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                VStack(spacing: 4) {
                    Text("Freed so far").font(.caption).foregroundStyle(.secondary)
                    RollingGB(bytes: freedSoFar)
                        .foregroundStyle(LinearGradient(colors: [.mint, .cyan], startPoint: .leading, endPoint: .trailing))
                }
                GlowBar(value: run.progress, tint: .purple, height: 12)
            }

            VStack(spacing: 8) {
                ForEach(run.steps) { step in StepRow(step: step) }
            }

            if run.finished {
                Button {
                    model.dismissRun()
                } label: {
                    Text("Done").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.5), radius: 30)
        .overlay { if run.finished && freedSoFar > 200_000_000 { Confetti() } }
    }

    var summary: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(LinearGradient(colors: [.mint, .green], startPoint: .top, endPoint: .bottom))
                .symbolEffect(.bounce, options: .nonRepeating)
            Text("All clean!").font(.title.bold())
            HStack(spacing: 6) {
                Text("You got back")
                RollingGB(bytes: freedSoFar, font: .system(size: 28, weight: .bold, design: .rounded))
            }
            Text("\(formatBytes(model.free)) free now").foregroundStyle(.secondary)
        }
    }
}

struct StepRow: View {
    let step: Step

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                switch step.status {
                case .waiting:
                    Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                case .running:
                    Image(systemName: step.item.symbol).foregroundStyle(step.item.tint)
                        .symbolEffect(.pulse, options: .repeating)
                case .finished(let outcome):
                    switch outcome {
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).transition(.scale)
                    case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary).transition(.scale)
                    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).transition(.scale)
                    }
                }
            }
            .font(.title3)
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(step.item.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    if case .finished = step.status, step.freed > 0 {
                        Text("+\(formatBytes(step.freed))").font(.caption.bold()).foregroundStyle(.mint)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                switch step.status {
                case .waiting:
                    Text("Waiting").font(.caption).foregroundStyle(.secondary)
                case .running:
                    Shimmer(tint: step.item.tint)
                case .finished(let outcome):
                    Text(outcome.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(isRunning ? step.item.tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .opacity(isWaiting ? 0.55 : 1)
    }

    var isRunning: Bool { if case .running = step.status { return true }; return false }
    var isWaiting: Bool { if case .waiting = step.status { return true }; return false }
}

// MARK: - Menu bar panel

struct MenuPanel: View {
    @ObservedObject var model: Model
    @StateObject private var stats = SystemStats()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppBadge(size: 22)
            HStack(spacing: 16) {
                ZStack {
                    Ring(value: model.used, tint: model.healthColor, lineWidth: 9)
                    Text("\(Int(model.used * 100))%").font(.caption.bold())
                }
                .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    RollingGB(bytes: model.free, font: .system(size: 28, weight: .bold, design: .rounded))
                    Text("free · swap \(String(format: "%.1f", model.swapGB)) GB · up \(Int(model.uptimeDays)) days")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()
            StatsBlock(stats: stats, model: model)
            if !model.vpns.isEmpty {
                Divider()
                VPNBlock(model: model)
            }
            Divider()
            BatteryBlock()
            Divider()
            KeepAwakeButton(compact: true)
            Divider()

            if let run = model.run, !run.finished {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cleaning step \(min(run.currentIndex + 1, run.steps.count)) of \(run.steps.count)…").font(.caption)
                    GlowBar(value: run.progress, tint: .purple, height: 8)
                }
            } else if let advice = model.restartAdvice {
                Label(advice, systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.orange)
            } else {
                Text("Up to \(formatBytes(model.cleanable)) can be cleaned.").font(.caption).foregroundStyle(.secondary)
            }

            Button {
                open()
            } label: {
                Label("Open MacDoc", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.purple).controlSize(.large)

            Button {
                model.selectSafe()
                model.showConfirm = true
                open()
            } label: {
                Label("Review safe items to clean…", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(model.isCleaning)

            Divider()
            HStack {
                Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: logFile)) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { model.refreshQuick(); stats.start() }
        .onDisappear { stats.stop() }
    }

    func open() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The app's icon and name.
struct AppBadge: View {
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: size, height: size)
            Text("MacDoc").font(.system(size: size * 0.55, weight: .bold, design: .rounded))
        }
    }
}
