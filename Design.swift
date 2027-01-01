// MacDoc's design language: the few text sizes, buttons, tabs, cards and lists every screen is
// made of. Screens use these and never a size of their own; Tests/run.sh checks that they do.
//
//   Text     pageTitle 20 · heading 15 · text 13 (strong: semibold) · note 12 · label 11
//   Figures  figure 13 · figureMedium 20 · figureLarge 30, rounded, digits of equal width
//   Buttons  one PrimaryButtonStyle (the theme's gradient) for what a screen is for;
//            SecondaryButtonStyle for the rest, which `themed()` and `sheet(width:)` set for every button
//   Tabs     TabPage for the parts of a page, like a folder: the chosen tab and its page are one shape
//   Lists    Paged: a page of rows at a time, so a list never makes the window scroll
//   Spaces   4 · 8 · 12 · 16 (between cards) · 24 (around a page)

import AppKit
import SwiftUI

// MARK: - Text

extension Font {
    static let pageTitle = Font.system(size: 20, weight: .bold, design: .rounded)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let text = Font.system(size: 13)
    static let strong = Font.system(size: 13, weight: .semibold)
    static let note = Font.system(size: 12)
    static let noteStrong = Font.system(size: 12, weight: .semibold)
    /// The smallest: a chart's scale, a unit, a count.
    static let label = Font.system(size: 11)
    static let labelStrong = Font.system(size: 11, weight: .semibold)

    static let figure = Font.system(size: FigureSize.small, weight: .semibold, design: .rounded).monospacedDigit()
    static let figureMedium = Font.system(size: FigureSize.medium, weight: .semibold, design: .rounded).monospacedDigit()
    static let figureLarge = Font.system(size: FigureSize.large, weight: .bold, design: .rounded).monospacedDigit()

    /// Symbols: beside text, on a row, on a card, and alone in the middle of a screen.
    static let symbol = Font.system(size: 13, weight: .semibold)
    static let symbolMedium = Font.system(size: 17)
    static let symbolLarge = Font.system(size: 26)
    static let symbolHero = Font.system(size: 48)
}

enum FigureSize {
    static let small: CGFloat = 13, medium: CGFloat = 20, large: CGFloat = 30
}

// MARK: - Spaces and shapes

enum Gap {
    static let small: CGFloat = 8, medium: CGFloat = 12, cards: CGFloat = 16, page: CGFloat = 24
}

enum Corner {
    static let small: CGFloat = 6, row: CGFloat = 10, card: CGFloat = 16
}

// MARK: - The window

/// The window has one size, so every page is laid out for it and nothing moves around.
enum WindowSize {
    static let width: CGFloat = 1080
    /// Under the title bar, which adds 32. Shorter only on a screen without room for it; pages can scroll there.
    @MainActor static let height = min(826, (NSScreen.screens.map(\.visibleFrame.height).min() ?? 858) - 32)
}

/// Keeps the window at its size: no full screen, no zoom and no tiling to a side of the screen.
struct FixedWindow: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            Self.fix(window)
            // SwiftUI sets the window up after this, and would bring some of it back.
            DispatchQueue.main.async { Self.fix(window) }
        }

        static func fix(_ window: NSWindow) {
            // macOS brings back the size the window had last time, which another version may have saved.
            var frame = window.frame
            let missing = NSSize(width: WindowSize.width - window.contentLayoutRect.width, height: WindowSize.height - window.contentLayoutRect.height)
            if abs(missing.width) > 0.5 || abs(missing.height) > 0.5 {
                frame.size.width += missing.width
                frame.size.height += missing.height
                frame.origin.y -= missing.height   // the top stays where it was
                if let screen = window.screen?.visibleFrame { frame.origin.y = max(frame.origin.y, screen.minY) }
                window.setFrame(frame, display: true)
            }
            window.styleMask.remove(.resizable)
            window.collectionBehavior.remove([.fullScreenPrimary, .fullScreenAuxiliary, .fullScreenAllowsTiling])
            window.collectionBehavior.insert([.fullScreenNone, .fullScreenDisallowsTiling])
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { if let window = view.window { Finder.fix(window) } }
}

// MARK: - Pages and cards

/// A page of the window, as tall as it, so what can grow fills it.
/// One with tabs keeps still: what's in the tab scrolls instead.
struct Page<Content: View>: View {
    var scrolls = true
    @ViewBuilder let content: Content

    var body: some View {
        let page = VStack(alignment: .leading, spacing: Gap.cards) { content }
            .padding(.horizontal, Gap.page).padding(.top, Gap.medium).padding(.bottom, Gap.cards)
        if scrolls {
            ScrollIfTaller { page }
        } else {
            page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Content that fills its place, and scrolls only when it's taller.
struct ScrollIfTaller<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { place in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: place.size.height, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .themedScroll(alwaysShown: true)
        }
    }
}

struct Panel: ViewModifier {
    var highlight: Color? = nil
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Corner.card, style: .continuous)
        content
            .padding(.horizontal, Gap.cards).padding(.vertical, highlight == nil ? Gap.cards : Gap.medium)   // a notice is slimmer
            .background(.white.opacity(0.05), in: shape)
            .overlay(shape.strokeBorder((highlight ?? .white).opacity(highlight == nil ? 0.08 : 0.6), lineWidth: 1))
    }
}

/// The background of one row in a list, lit under the pointer.
private struct RowCard: ViewModifier {
    var chosen: Bool
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Gap.medium).padding(.vertical, Gap.small)
            .background(.white.opacity(hovering || chosen ? 0.09 : 0.04), in: RoundedRectangle(cornerRadius: Corner.row, style: .continuous))
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func panel(highlight: Color? = nil) -> some View { modifier(Panel(highlight: highlight)) }
    func rowCard(chosen: Bool = false) -> some View { modifier(RowCard(chosen: chosen)) }

    /// The look of every popup.
    func sheet(width: CGFloat) -> some View {
        padding(Gap.page).frame(width: width).background(Backdrop()).font(.text).buttonStyle(SecondaryButtonStyle())
            .preferredColorScheme(.dark)
    }
}

/// A card's name, with its symbol in front.
struct CardTitle: View {
    let title: String, symbol: String
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Gap.small) {
            Image(systemName: symbol).font(.symbol).foregroundStyle(palette.accent).frame(width: 20)
            Text(title).font(.heading).lineLimit(1)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// A part's name in a menu bar panel, its symbol above those of the rows.
struct PanelTitle: View {
    let title: String, symbol: String
    var body: some View {
        HStack(spacing: Gap.small) {
            Image(systemName: symbol).font(.symbol).frame(width: 20)
            Text(title).font(.strong)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// A card with a name, and room beside it for a button or a short status. Fills the space it's given.
struct Card<Content: View, Accessory: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.medium) {
            HStack(spacing: Gap.small) {
                CardTitle(title: title, symbol: symbol)
                Spacer(minLength: Gap.small)
                accessory.font(.note).foregroundStyle(.secondary)
            }
            .frame(minHeight: 24)   // a card with a small button is no taller than one without
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panel()
    }
}

extension Card where Accessory == EmptyView {
    init(title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, symbol: symbol, accessory: { EmptyView() }, content: content)
    }
}

/// A list's name and what it is about, outside a card, with its controls at the far end.
struct SectionTitle<Controls: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(spacing: Gap.small) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.heading).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty { Text(detail).font(.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Gap.small)
            controls
        }
    }
}

// MARK: - Buttons

extension [Color] {
    /// For something that quits, removes or needs care.
    static let warning: [Color] = [.orange, .red]
    static let success: [Color] = [.green, .teal]
}

/// The main action on a screen: a pill in the theme's gradient.
/// Drawn by the app itself, so the menu bar panel's see-through background can't wash it pink
/// the way it does a system prominent button.
struct PrimaryButtonStyle: ButtonStyle {
    var colors: [Color]? = nil
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let colors = self.colors ?? palette.colors
        PillButton(configuration: configuration, color: .white,
                   fill: AnyShapeStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)), glow: colors[0])
    }
}

/// Every other button: the same pill, in glass.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PillButton(configuration: configuration, color: configuration.role == .destructive ? Color(red: 1, green: 0.45, blue: 0.42) : .white,
                   fill: AnyShapeStyle(.white.opacity(0.11)), glow: nil)
    }
}

private struct PillButton: View {
    let configuration: ButtonStyleConfiguration
    let color: Color, fill: AnyShapeStyle, glow: Color?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var hovering = false

    var body: some View {
        let small = controlSize == .small || controlSize == .mini
        configuration.label
            .font(small ? .noteStrong : .strong).lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, small ? 10 : 14).frame(height: small ? 24 : 30)
            .background(fill, in: Capsule())
            .overlay(Capsule().fill(.white.opacity(hovering && isEnabled ? 0.10 : 0)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
            .shadow(color: (glow ?? .clear).opacity(isEnabled ? 0.4 : 0), radius: 6, y: 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// What a button that opens a menu says, with the arrow that gives the menu away.
struct MenuLabel: View {
    let text: String, symbol: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(text).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").imageScale(.small).opacity(0.7)
        }
    }
}

/// Shows a file where it is, from any row that names one.
struct FinderButton: View {
    let path: String
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "magnifyingglass") }
            .controlSize(.small).help("Show in Finder")
            .accessibilityLabel("Show \((path as NSString).lastPathComponent) in Finder")
    }
}

// MARK: - Tabs

struct PageTab<Value: Hashable>: Identifiable {
    let value: Value, title: String, symbol: String
    var detail = ""
    var id: Value { value }
}

/// The parts of a page, like a folder: the chosen tab and the page under it are one shape in one colour.
struct TabPage<Value: Hashable, Content: View>: View {
    @Binding var selection: Value
    let tabs: [PageTab<Value>]
    /// In the menu bar's panel: as tall as its content, which has its own margins.
    var hugs = false
    @ViewBuilder let content: Content
    @Namespace private var folder

    var body: some View {
        let page = UnevenRoundedRectangle(topLeadingRadius: selection == tabs.first?.value ? 0 : Corner.card, bottomLeadingRadius: Corner.card,
                                          bottomTrailingRadius: Corner.card, topTrailingRadius: Corner.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    Button { withAnimation(.snappy(duration: 0.25)) { selection = tab.value } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.symbol)
                            Text(tab.title)
                            if !tab.detail.isEmpty { Text(tab.detail).font(.note).monospacedDigit().opacity(0.75) }
                        }
                    }
                    .buttonStyle(FolderTabStyle(on: selection == tab.value, first: tab.value == tabs.first?.value, folder: folder))
                    .accessibilityAddTraits(selection == tab.value ? .isSelected : [])
                }
            }
            Group {
                if hugs {
                    content
                } else {
                    ScrollIfTaller { VStack(alignment: .leading, spacing: Gap.cards) { content }.padding(Gap.cards) }
                        .id(selection)   // each tab starts at its top
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(folderColor, in: page)
            .clipShape(page)
        }
    }
}

private let folderColor = Color.white.opacity(0.08)

private struct FolderTabStyle: ButtonStyle {
    let on: Bool, first: Bool, folder: Namespace.ID
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.strong).lineLimit(1).fixedSize()
            .foregroundStyle(.white.opacity(on ? 1 : hovering ? 0.9 : 0.65))
            .padding(.horizontal, 16).frame(height: 40)
            .background {
                if on {
                    FolderTab(first: first).fill(folderColor).matchedGeometryEffect(id: "tab", in: folder)
                } else {
                    RoundedRectangle(cornerRadius: Corner.row, style: .continuous).fill(.white.opacity(hovering ? 0.06 : 0)).padding(4)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Round on top, and curving out into the page at the bottom; straight down on the page's own left edge.
private struct FolderTab: Shape {
    let first: Bool
    func path(in r: CGRect) -> Path {
        let top = Corner.card * 0.75, foot = Gap.small
        var p = Path()
        p.move(to: CGPoint(x: first ? r.minX : r.minX - foot, y: r.maxY))
        if !first { p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: foot) }
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: top)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: top)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX + foot, y: r.maxY), radius: foot)
        p.addLine(to: CGPoint(x: r.maxX + foot, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Lists

/// A list shown a page at a time. It keeps its height on the last page, so its buttons stay put.
struct Paged<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let size: Int
    var columns = 1
    var spacing: CGFloat = 6
    /// Goes back to the first page when this changes: a search or another order.
    var resetOn: AnyHashable = 0
    /// Buttons for the whole list, on the line with the page arrows.
    var buttons: AnyView? = nil
    @ViewBuilder let row: (Item) -> Row
    @State private var page = 0

    var body: some View {
        let range = pageRange(page, size: size, count: items.count)
        let pages = pageCount(items.count, size: size)
        let missing = pages > 1 ? size - range.count : 0
        VStack(alignment: .leading, spacing: Gap.small) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.small), count: columns), spacing: spacing) {
                ForEach(items[range]) { row($0).transition(.listRow) }
                ForEach(0..<missing, id: \.self) { _ in row(items[0]).hidden() }
            }
            .rowsStayInside()
            if pages > 1 || buttons != nil {
                HStack(spacing: Gap.small) {
                    buttons
                    Spacer(minLength: 0)
                    if pages > 1 {
                        Text("\(range.lowerBound + 1)–\(range.upperBound) of \(items.count)").font(.note).foregroundStyle(.secondary).monospacedDigit()
                        turn("chevron.left", "Previous page", to: page - 1, ok: page > 0)
                        turn("chevron.right", "Next page", to: page + 1, ok: page < pages - 1)
                    }
                }
                .controlSize(.small)
            }
        }
        .onChange(of: resetOn) { page = 0 }
        .onChange(of: pages) { page = min(page, max(pages - 1, 0)) }
    }

    private func turn(_ symbol: String, _ name: String, to next: Int, ok: Bool) -> some View {
        Button { withAnimation(.snappy(duration: 0.25)) { page = next } } label: { Image(systemName: symbol) }
            .disabled(!ok).help(name).accessibilityLabel(name)
    }
}

func pageCount(_ count: Int, size: Int) -> Int { max((count + size - 1) / size, 1) }

/// The rows on a page; the last page when the list got shorter than that.
func pageRange(_ page: Int, size: Int, count: Int) -> Range<Int> {
    let start = min(max(page, 0), pageCount(count, size: size) - 1) * size
    return start..<min(start + size, count)
}
