import SwiftUI

/// A colour theme: the accent gradient (selected tab, main buttons, progress, scroll bar)
/// and the window's background. Chosen in Settings; MacDoc is the original look.
struct Palette: Identifiable, Equatable {
    let id: String
    let name: String
    let colors: [Color]
    let background: [Color]

    var accent: Color { colors[0] }
    var gradient: LinearGradient { LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing) }
    var backdrop: LinearGradient { LinearGradient(colors: background, startPoint: .topLeading, endPoint: .bottomTrailing) }

    static let all: [Palette] = [
        Palette(id: "macdoc", name: "MacDoc", colors: [.purple, .blue],
                background: [Color(red: 0.07, green: 0.08, blue: 0.16), Color(red: 0.13, green: 0.07, blue: 0.20)]),
        Palette(id: "sunset", name: "Sunset", colors: [Color(red: 0.96, green: 0.33, blue: 0.55), Color(red: 1.0, green: 0.60, blue: 0.20)],
                background: [Color(red: 0.12, green: 0.07, blue: 0.11), Color(red: 0.19, green: 0.08, blue: 0.11)]),
        Palette(id: "ocean", name: "Ocean", colors: [Color(red: 0.13, green: 0.80, blue: 0.85), Color(red: 0.20, green: 0.45, blue: 1.0)],
                background: [Color(red: 0.04, green: 0.09, blue: 0.15), Color(red: 0.05, green: 0.12, blue: 0.21)]),
        Palette(id: "forest", name: "Forest", colors: [Color(red: 0.30, green: 0.85, blue: 0.45), Color(red: 0.10, green: 0.65, blue: 0.62)],
                background: [Color(red: 0.05, green: 0.10, blue: 0.09), Color(red: 0.06, green: 0.14, blue: 0.12)]),
        Palette(id: "graphite", name: "Graphite", colors: [Color(white: 0.72), Color(white: 0.45)],
                background: [Color(red: 0.08, green: 0.08, blue: 0.09), Color(red: 0.13, green: 0.13, blue: 0.14)]),
    ]
    static let standard = all[0]
    static func named(_ id: String) -> Palette { all.first { $0.id == id } ?? standard }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.standard }
extension AnyTransition {
    /// How every list row arrives: rising into place from below, never from beside its section.
    /// It fades out where it is. Use it inside `rowsStayInside()`.
    static var listRow: AnyTransition {
        .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }
}

extension View {
    /// Cuts rows off at the list's edge while they move, so they never show outside their section.
    func rowsStayInside() -> some View { clipped() }
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension View {
    /// Puts the chosen theme into the environment of a window or panel.
    func themed() -> some View { modifier(ThemeRoot()) }
}

private struct ThemeRoot: ViewModifier {
    @AppStorage("theme") private var theme = Palette.standard.id
    func body(content: Content) -> some View { content.environment(\.palette, Palette.named(theme)) }
}

/// The window background in the current theme.
struct Backdrop: View {
    @Environment(\.palette) private var palette
    var body: some View { Rectangle().fill(palette.backdrop) }
}

/// A switch in the size System Settings uses, the same everywhere in MacDoc.
struct MacSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).controlSize(.mini)
    }
}

extension ToggleStyle where Self == MacSwitchStyle {
    static var macSwitch: MacSwitchStyle { MacSwitchStyle() }
}

/// The main action on a screen: a pill in the theme's gradient.
/// Drawn by the app itself, so the menu bar panel's see-through background can't wash it pink
/// the way it does a system prominent button.
struct PrimaryButtonStyle: ButtonStyle {
    var colors: [Color]? = nil
    var large = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let colors = self.colors ?? palette.colors
        return configuration.label
            .font(large ? .headline : .callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 18 : 14).padding(.vertical, large ? 9 : 6)
            .background(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
            .shadow(color: colors[0].opacity(isEnabled ? 0.45 : 0), radius: 8, y: 2)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// How a list is ordered: a button that says so, opening the choices with the current one ticked.
struct SortMenu<Value: Hashable>: View {
    @Binding var selection: Value
    /// `name` shows on the button, `order` explains it in the menu ("largest first").
    let options: [(value: Value, name: String, order: String)]

    var body: some View {
        Menu {
            Picker("Sort by", selection: $selection) {
                ForEach(options, id: \.value) { Text("\($0.name), \($0.order)").tag($0.value) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort by: \(options.first { $0.value == selection }?.name ?? "")", systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Choose how this list is ordered")
    }
}

extension View {
    /// A thin scroll bar in the app's style in place of the system one, which is thick and grey
    /// when macOS is set to always show scroll bars. It shows while scrolling or when the pointer
    /// is near the edge, and it can be dragged.
    func themedScroll() -> some View { modifier(ThemedScroller()) }
}

private struct ScrollMetrics: Equatable {
    var offset: CGFloat = 0     // how far down the content is scrolled
    var content: CGFloat = 0
    var visible: CGFloat = 0
}

private struct ThemedScroller: ViewModifier {
    @Environment(\.palette) private var palette
    @State private var position = ScrollPosition(edge: .top)
    @State private var metrics = ScrollMetrics()
    @State private var scrolling = false
    @State private var hovering = false
    @State private var dragStart: CGFloat?
    @State private var hide: Task<Void, Never>?

    private let inset: CGFloat = 4

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                ScrollMetrics(offset: g.contentOffset.y + g.contentInsets.top,
                              content: g.contentSize.height, visible: g.containerSize.height)
            } action: { old, new in
                metrics = new
                if old.offset != new.offset { showWhileScrolling() }
            }
            .overlay(alignment: .trailing) { bar }
    }

    private var maxOffset: CGFloat { max(metrics.content - metrics.visible, 0) }
    private var track: CGFloat { max(metrics.visible - inset * 2, 0) }
    private var thumb: CGFloat { max(30, track * metrics.visible / max(metrics.content, 1)) }

    @ViewBuilder private var bar: some View {
        if maxOffset > 1 {
            let active = hovering || dragStart != nil
            let y = inset + (track - thumb) * min(max(metrics.offset / maxOffset, 0), 1)
            ZStack(alignment: .topTrailing) {
                Color.clear
                Capsule()
                    .fill(active ? AnyShapeStyle(LinearGradient(colors: palette.colors, startPoint: .top, endPoint: .bottom))
                                 : AnyShapeStyle(Color.white.opacity(0.3)))
                    .frame(width: active ? 7 : 5, height: thumb)
                    .offset(x: -3, y: y)
            }
            .frame(width: 16)
            .contentShape(Rectangle())
            .opacity(scrolling || active ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: scrolling || active)
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStart == nil { dragStart = metrics.offset }
                    let perPoint = maxOffset / max(track - thumb, 1)
                    let target = (dragStart ?? 0) + value.translation.height * perPoint
                    position.scrollTo(y: min(max(target, 0), maxOffset))
                }
                .onEnded { _ in dragStart = nil })
        }
    }

    private func showWhileScrolling() {
        if !scrolling { scrolling = true }
        hide?.cancel()
        hide = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { scrolling = false }
        }
    }
}
