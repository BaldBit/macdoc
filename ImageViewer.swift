// A bigger look at an image in the clipboard, beside the popup: zoom in and out, drag to move around.

import AppKit
import SwiftUI

/// Where the viewer goes: beside the popup, on whichever side has room, tops lined up.
func viewerOrigin(size: CGSize, popup: CGRect, screen: CGRect, gap: CGFloat = 8) -> CGPoint {
    let right = popup.maxX + gap, left = popup.minX - gap - size.width
    let x = right + size.width <= screen.maxX ? right : left >= screen.minX ? left : screen.midX - size.width / 2
    return CGPoint(x: x, y: max(screen.minY, min(popup.maxY, screen.maxY) - size.height))
}

/// The popup keeps the keyboard while this is open, so it never becomes the key window.
private final class ViewerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// Buttons work on the first click, though the window isn't key.
private final class ViewerHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Keeps an image smaller than the window in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let size = documentView?.frame.size else { return rect }
        if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
        if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}

/// The image. Drag it to move around; double-click to switch between actual size and the whole image.
private final class PannableImage: NSView {
    var onDoubleClick: ((NSPoint) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?(convert(event.locationInWindow, from: nil)) } else { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event: NSEvent) { pan(dx: event.deltaX, dy: event.deltaY) }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set() }

    /// Moves the image with the pointer, by points on screen.
    func pan(dx: CGFloat, dy: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.x -= dx / scroll.magnification
        bounds.origin.y += dy / scroll.magnification
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

/// Scrolls and pinches as usual; Command and the wheel zooms, for a mouse.
private final class ZoomScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let documentView else { return super.scrollWheel(with: event) }
        let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        setMagnification(magnification * exp(step), centeredAt: documentView.convert(event.locationInWindow, from: nil))
    }
}

@MainActor
final class ImageViewer: ObservableObject {
    static let size = CGSize(width: 640, height: 480)
    static let barHeight: CGFloat = 40

    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var loading = false
    @Published private(set) var title = ""
    /// The zoom that shows the whole image, never bigger than its actual size. It can't zoom out further.
    private(set) var fit: CGFloat = 1
    private(set) var shown: UUID?
    private var panel: ViewerPanel?
    fileprivate let scroll = ZoomScrollView()
    private let image = PannableImage()
    private var boundsObserver: NSObjectProtocol?

    var isOpen: Bool { panel?.isVisible ?? false }
    var canZoomIn: Bool { zoom < scroll.maxMagnification * 0.999 }
    var canZoomOut: Bool { zoom > fit * 1.001 }

    func show(_ clip: Clip, at url: URL, beside popup: NSWindow) {
        guard clip.id != shown || !isOpen else { return }
        shown = clip.id
        title = "\(clip.width) × \(clip.height)"
        loading = true
        image.layer?.contents = nil
        let panel = preparedPanel()
        panel.sharingType = popup.sharingType
        let screen = popup.screen?.visibleFrame ?? popup.frame
        panel.setFrameOrigin(viewerOrigin(size: Self.size, popup: popup.frame, screen: screen))
        panel.orderFrontRegardless()

        // Points for the image's pixels, so 100% is sharp on this screen.
        let scale = popup.backingScaleFactor
        setSize(CGSize(width: max(CGFloat(clip.width) / scale, 1), height: max(CGFloat(clip.height) / scale, 1)))
        Task {
            let picture = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = openPicture(url) else { return nil }
                // Full size, up to the largest picture a layer can hold.
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 16384] as CFDictionary)
            }.value
            guard shown == clip.id else { return }   // moved on to another image meanwhile
            image.layer?.contents = picture
            loading = false
            if picture == nil { title = "This image can't be opened" }
        }
    }

    func close() {
        panel?.orderOut(nil)
        shown = nil
        image.layer?.contents = nil   // a big image is a lot of memory to keep for nothing
    }

    func zoomIn() { setZoom(scroll.magnification * 1.4) }
    func zoomOut() { setZoom(scroll.magnification / 1.4) }
    func showWhole() { setZoom(fit) }

    private func setZoom(_ value: CGFloat, at point: NSPoint? = nil) {
        let visible = scroll.documentVisibleRect
        scroll.setMagnification(min(max(value, scroll.minMagnification), scroll.maxMagnification),
                                centeredAt: point ?? NSPoint(x: visible.midX, y: visible.midY))
    }

    private func setSize(_ size: CGSize) {
        let room = CGSize(width: Self.size.width, height: Self.size.height - Self.barHeight)
        fit = min(1, room.width / size.width, room.height / size.height)
        scroll.minMagnification = 0.0001   // lets the old zoom go before the new limits apply
        scroll.maxMagnification = 100
        scroll.magnification = 1
        image.setFrameSize(size)
        scroll.minMagnification = fit
        scroll.maxMagnification = 8
        setZoom(fit)
        zoom = scroll.magnification
    }

    private func preparedPanel() -> ViewerPanel {
        if let panel { return panel }
        scroll.frame = CGRect(origin: .zero, size: CGSize(width: Self.size.width, height: Self.size.height - Self.barHeight))
        scroll.contentView = CenteringClipView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.allowsMagnification = true
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        image.wantsLayer = true
        image.layer?.contentsGravity = .resize
        image.onDoubleClick = { [weak self] point in
            guard let self else { return }
            setZoom(canZoomOut ? fit : max(1, fit * 2), at: point)
        }
        scroll.documentView = image
        scroll.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.zoom != self.scroll.magnification else { return }
                self.zoom = self.scroll.magnification
            }
        }

        let panel = ViewerPanel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = "Clipboard image"
        let view = ViewerHost(rootView: ImageViewerView(viewer: self).themed())
        view.sizingOptions = []
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        self.panel = panel
        return panel
    }
}

private struct ScrollArea: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { scroll }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

private struct ImageViewerView: View {
    @ObservedObject var viewer: ImageViewer

    var body: some View {
        VStack(spacing: 0) {
            ScrollArea(scroll: viewer.scroll)
                .background(.black.opacity(0.35))
                .overlay { if viewer.loading { ProgressView().controlSize(.small) } }
            HStack(spacing: 6) {
                Text(viewer.title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                button("minus.magnifyingglass", "Zoom out (−)", enabled: viewer.canZoomOut) { viewer.zoomOut() }
                Text("\(Int((viewer.zoom * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 44)
                button("plus.magnifyingglass", "Zoom in (+)", enabled: viewer.canZoomIn) { viewer.zoomIn() }
                button("arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", "Show the whole image (0)", enabled: viewer.canZoomOut) { viewer.showWhole() }
                button("xmark", "Close (Esc)", enabled: true) { viewer.close() }
            }
            .padding(.horizontal, 12)
            .frame(height: ImageViewer.barHeight)
        }
        .frame(width: ImageViewer.size.width, height: ImageViewer.size.height)
        .background(Backdrop())
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
        .preferredColorScheme(.dark)
    }

    private func button(_ symbol: String, _ help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(help).accessibilityLabel(help)
    }
}
