import SwiftUI

/// The app's own colours, shared by its main buttons, the selected tab and the scroll bar.
enum Theme {
    static let primary: [Color] = [.purple, .blue]
}

/// The main action on a screen: a pill in the app's purple-to-blue gradient.
/// Drawn by the app itself, so the menu bar panel's see-through background can't wash it pink
/// the way it does a system prominent button.
struct PrimaryButtonStyle: ButtonStyle {
    var colors: [Color] = Theme.primary
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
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
                    .fill(active ? AnyShapeStyle(LinearGradient(colors: Theme.primary, startPoint: .top, endPoint: .bottom))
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
