// Smooth, cheap animation for live values.
//
// On macOS 27 every frame of a SwiftUI animation re-lays out the whole window: one pulsing
// dot cost a full processor core, a number rolling every 1.5 s half a core. Core Animation
// runs in macOS's window server instead and costs almost nothing, so everything that moves
// on its own (rolling numbers, bars, rings, live charts, the live dot, shimmers) is drawn
// here with layers. SwiftUI animation is kept for things you do: hover, clicks, tab changes.

import AppKit
import QuartzCore
import SwiftUI

// MARK: - Shared

/// A layer-backed view that never takes clicks (SwiftUI around it handles hover and taps)
/// and lays its layers out without animation when it is resized.
class LayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutLayers()
        CATransaction.commit()
    }

    func layoutLayers() {}
}

/// An ease-out that settles quickly, like a soft spring.
let smoothTiming = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)

func animateLayers(_ duration: Double, _ changes: () -> Void) {
    CATransaction.begin()
    CATransaction.setAnimationDuration(duration)
    CATransaction.setAnimationTimingFunction(smoothTiming)
    changes()
    CATransaction.commit()
}

extension Color {
    var cg: CGColor { NSColor(self).cgColor }
}

/// The rounded system font with digits that all take the same width.
func roundedFont(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
    return NSFont(descriptor: rounded, size: size) ?? base
}

// MARK: - Rolling text

final class RollingField: NSTextField {
    /// What it shows, and the size of what was last measured: a page is laid out many times between two values.
    var shown: RollingText.Look?
    var measured: (look: RollingText.Look, size: CGSize)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Text that rolls to a new value: up when the number grows, down when it shrinks.
struct RollingText: NSViewRepresentable {
    struct Look: Equatable { let text: String, unit: String, size: CGFloat, weight: NSFont.Weight, color: Color?, unitColor: Color? }
    let text: String
    var unit = ""
    var size: CGFloat = 17
    var weight: NSFont.Weight = .semibold
    var color: Color? = nil
    var unitColor: Color? = nil
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> RollingField {
        let field = RollingField(labelWithString: "")
        field.wantsLayer = true
        field.layer?.masksToBounds = true
        field.lineBreakMode = .byClipping
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.attributedStringValue = attributed()
        field.shown = look
        return field
    }

    func updateNSView(_ field: RollingField, context: Context) {
        let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        if field.appearance?.name != appearance { field.appearance = NSAppearance(named: appearance) }
        guard field.shown != look else { return }
        field.shown = look
        let new = attributed()
        guard field.attributedStringValue.string != new.string else {
            field.attributedStringValue = new
            return
        }
        let old = number(field.attributedStringValue.string)
        if !field.attributedStringValue.string.isEmpty {
            let roll = CATransition()
            roll.type = .push
            roll.subtype = number(new.string) >= old ? .fromTop : .fromBottom
            roll.duration = 0.35
            roll.timingFunction = smoothTiming
            field.layer?.add(roll, forKey: "roll")
        }
        field.attributedStringValue = new
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RollingField, context: Context) -> CGSize? {
        if let measured = nsView.measured, measured.look == look { return measured.size }
        // Measured in the field itself, which keeps what it shows: only an update changes that, with a roll.
        let shown = nsView.attributedStringValue
        nsView.attributedStringValue = attributed()
        var size = nsView.intrinsicContentSize
        size.width = size.width.rounded(.up)
        nsView.attributedStringValue = shown
        // Before it's in the window it doesn't know the screen's pixels, and can come out slightly narrower.
        if nsView.window != nil { nsView.measured = (look, size) }
        return size
    }

    private var look: Look { Look(text: text, unit: unit, size: size, weight: weight, color: color, unitColor: unitColor) }

    private func attributed() -> NSAttributedString {
        let main = color.map { NSColor($0) } ?? .labelColor
        let result = NSMutableAttributedString(string: text, attributes: [.font: roundedFont(size, weight), .foregroundColor: main])
        if !unit.isEmpty {
            result.append(NSAttributedString(string: " " + unit, attributes: [
                .font: roundedFont(max(size * 0.42, 10), .medium),
                .foregroundColor: unitColor.map { NSColor($0) } ?? NSColor.secondaryLabelColor,
            ]))
        }
        // A hair too little room must not push the unit to a second line, out of sight.
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byClipping
        result.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func number(_ s: String) -> Double {
        Double(s.prefix { $0.isNumber || $0 == "." || $0 == "-" }) ?? 0
    }
}

// MARK: - Bars

final class BarLayerView: LayerView {
    let track = CALayer()
    let fill = CAGradientLayer()
    var fraction = 0.0
    private var shownOnce = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.addSublayer(track)
        layer?.addSublayer(fill)
        fill.shadowOffset = .zero
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func fillFrame(_ f: Double) -> CGRect {
        let b = bounds
        let w = f <= 0 ? 0 : max(b.width * f, b.height)
        return CGRect(x: 0, y: 0, width: min(w, b.width), height: b.height)
    }

    override func layoutLayers() {
        let radius = min(bounds.width, bounds.height) / 2
        track.frame = bounds
        track.cornerRadius = radius
        fill.cornerRadius = radius
        guard bounds.width > 0, bounds.height > 0 else { return }
        if !shownOnce {
            // First time on screen: grow from nothing.
            shownOnce = true
            fill.frame = fillFrame(0)
            DispatchQueue.main.async { animateLayers(0.8) { self.fill.frame = self.fillFrame(self.fraction) } }
        } else {
            fill.frame = fillFrame(fraction)
        }
    }

    func set(_ value: Double) {
        guard abs(value - fraction) > 0.0005 else { return }
        fraction = value
        guard shownOnce, bounds.width > 0 else { return }
        animateLayers(0.6) { fill.frame = fillFrame(value) }
    }
}

/// A rounded bar that glides to its new length.
struct SmoothBar: NSViewRepresentable {
    let value: Double
    var colors: [Color]
    var glow: Color? = nil
    var trackColor: Color = .white.opacity(0.07)

    func makeNSView(context: Context) -> BarLayerView {
        let view = BarLayerView()
        view.fraction = clamp(value)
        return view
    }

    func updateNSView(_ view: BarLayerView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.track.backgroundColor = trackColor.cg
        view.fill.colors = colors.map(\.cg)
        view.fill.startPoint = CGPoint(x: 0, y: 0.5)
        view.fill.endPoint = CGPoint(x: 1, y: 0.5)
        view.fill.shadowColor = glow?.cg
        view.fill.shadowOpacity = glow == nil ? 0 : 0.7
        view.fill.shadowRadius = 5
        CATransaction.commit()
        view.set(clamp(value))
    }

    private func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
}

// MARK: - Ring

final class RingLayerView: LayerView {
    let track = CAShapeLayer()
    let glowHolder = CALayer()
    let gradient = CAGradientLayer()
    let arc = CAShapeLayer()
    var lineWidth: CGFloat = 18
    var value = 0.0
    private var shownOnce = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        track.fillColor = nil
        arc.fillColor = nil
        arc.strokeColor = NSColor.white.cgColor
        arc.lineCap = .round
        arc.strokeEnd = 0
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)   // the colours start at 12 o'clock
        gradient.mask = arc
        glowHolder.addSublayer(gradient)
        glowHolder.shadowOffset = .zero
        glowHolder.shadowRadius = 10
        glowHolder.shadowOpacity = 0.6
        layer?.addSublayer(track)
        layer?.addSublayer(glowHolder)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutLayers() {
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let rect = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let radius = side / 2
        // Clockwise from 12 o'clock, stroked fully inside the view so nothing is clipped.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: radius, y: radius), radius: max(radius - lineWidth / 2, 1), startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [track, arc] {
            shape.frame = CGRect(origin: .zero, size: rect.size)
            shape.path = path
            shape.lineWidth = lineWidth
        }
        track.frame = rect
        glowHolder.frame = rect
        gradient.frame = CGRect(origin: .zero, size: rect.size)
        if !shownOnce {
            shownOnce = true
            DispatchQueue.main.async { self.animate(to: self.value, duration: 1.2) }
        }
    }

    func set(_ v: Double) {
        guard abs(v - value) > 0.0005 else { return }
        value = v
        if shownOnce { animate(to: v, duration: 0.9) }
    }

    private func animate(to v: Double, duration: Double) {
        animateLayers(duration) { arc.strokeEnd = v }
    }
}

/// A ring that sweeps to its value, with a soft glow.
struct SmoothRing: NSViewRepresentable {
    let value: Double
    let tint: Color
    var lineWidth: CGFloat = 18

    func makeNSView(context: Context) -> RingLayerView {
        let view = RingLayerView()
        view.lineWidth = lineWidth
        view.value = clamp(value)
        return view
    }

    func updateNSView(_ view: RingLayerView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.track.strokeColor = Color.white.opacity(0.08).cg
        // Starts and ends on the same shade, so the round start cap shows no hard edge.
        view.gradient.colors = [tint.opacity(0.6).cg, tint.cg, tint.opacity(0.6).cg]
        view.glowHolder.shadowColor = tint.cg
        CATransaction.commit()
        view.set(clamp(value))
    }

    private func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
}

// MARK: - Live dot and sweeps

final class PulseLayerView: LayerView {
    let halo = CALayer()
    let dot = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.addSublayer(halo)
        layer?.addSublayer(dot)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.6
        scale.toValue = 1.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.6
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(group, forKey: "pulse")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutLayers() {
        let side = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        halo.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        halo.position = center
        halo.cornerRadius = side / 2
        dot.bounds = CGRect(x: 0, y: 0, width: side / 2, height: side / 2)
        dot.position = center
        dot.cornerRadius = side / 4
    }
}

/// A dot whose halo keeps pulsing: the numbers are live.
struct PulseDot: NSViewRepresentable {
    var tint: Color = .green

    func makeNSView(context: Context) -> PulseLayerView { PulseLayerView() }

    func updateNSView(_ view: PulseLayerView, context: Context) {
        view.halo.backgroundColor = tint.opacity(0.45).cg
        view.dot.backgroundColor = tint.cg
    }
}

final class SweepLayerView: LayerView {
    let shine = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.masksToBounds = true
        shine.startPoint = CGPoint(x: 0, y: 0.5)
        shine.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(shine)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutLayers() {
        let width = max(bounds.width * 0.45, 24)
        shine.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        shine.removeAnimation(forKey: "sweep")
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -width / 2
        move.toValue = bounds.width + width / 2
        move.duration = 1.4
        move.repeatCount = .infinity
        shine.add(move, forKey: "sweep")
    }
}

/// A soft light sweeping across, for something still being worked out.
struct Sweep: NSViewRepresentable {
    var tint: Color
    var cornerRadius: CGFloat = 6
    var trackColor: Color = .clear

    func makeNSView(context: Context) -> SweepLayerView { SweepLayerView() }

    func updateNSView(_ view: SweepLayerView, context: Context) {
        view.layer?.cornerRadius = cornerRadius
        view.layer?.backgroundColor = trackColor.cg
        view.shine.colors = [tint.opacity(0).cg, tint.opacity(0.55).cg, tint.opacity(0).cg]
    }
}

// MARK: - Live chart

/// The last few minutes as smooth lines that scroll continuously to the left.
/// When a sample arrives the lines are redrawn one step to the right and glide back
/// over exactly one sampling interval, so they never stop or jump.
final class ChartLayerView: LayerView {
    struct Line { let values: [Double]; let color: Color; let filled: Bool }

    let plot = CALayer()
    private var lineLayers: [CAShapeLayer] = []
    private var fillLayers: [(gradient: CAGradientLayer, mask: CAShapeLayer)] = []
    var lines: [Line] = []
    var top = 1.0
    var slots = 81
    var interval = 1.5
    private var lastStamp: Date?
    private var lastStep: CGFloat?

    /// The space between two values. Until there are enough to fill the chart, those there are
    /// spread over its whole width, so it never starts out as an empty box.
    static func step(width: CGFloat, count: Int, slots: Int) -> CGFloat {
        width / CGFloat(min(max(count - 1, 1), slots - 1))
    }
    private var step: CGFloat { Self.step(width: bounds.width, count: lines.map(\.values.count).max() ?? 0, slots: slots) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.masksToBounds = true
        layer?.addSublayer(plot)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(lines: [Line], top: Double, stamp: Date?) {
        let newSample = stamp != lastStamp
        lastStamp = stamp
        self.lines = lines
        self.top = top
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        redraw()
        CATransaction.commit()
        let step = step, old = lastStep ?? step
        guard newSample, bounds.width > 0 else { return }
        lastStep = step
        guard lines.contains(where: { $0.values.count > 2 }) else { return }
        // From where the points were: one step to the right and, while the chart is still
        // filling, as far apart as they were then. The oldest stays at the left edge.
        let scale = old / step
        let glide = CABasicAnimation(keyPath: "transform")
        glide.fromValue = CATransform3DMakeAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: 1, tx: bounds.width / 2 * (1 - scale) + old, ty: 0))
        glide.toValue = CATransform3DIdentity
        glide.duration = interval
        glide.timingFunction = CAMediaTimingFunction(name: .linear)
        plot.add(glide, forKey: "glide")
    }

    override func layoutLayers() {
        redraw()
    }

    private func redraw() {
        plot.frame = bounds
        while lineLayers.count < lines.count {
            let fillMask = CAShapeLayer()
            let gradient = CAGradientLayer()
            gradient.mask = fillMask
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            let line = CAShapeLayer()
            line.fillColor = nil
            line.lineWidth = 2
            line.lineCap = .round
            line.lineJoin = .round
            plot.addSublayer(gradient)
            plot.addSublayer(line)
            fillLayers.append((gradient, fillMask))
            lineLayers.append(line)
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let step = step
        for (i, line) in lines.enumerated() {
            // Newest value at the right edge; older ones step to the left.
            let points = line.values.suffix(slots + 1).reversed().enumerated().map { j, v in
                CGPoint(x: bounds.width - CGFloat(j) * step,
                        y: min(max(CGFloat(v / max(top, .leastNonzeroMagnitude)) * bounds.height, 0), bounds.height))
            }.reversed()
            let path = smoothPath(Array(points))
            lineLayers[i].path = path
            lineLayers[i].strokeColor = line.color.cg
            let fill = fillLayers[i]
            fill.gradient.frame = bounds
            fill.mask.frame = bounds
            fill.gradient.isHidden = !line.filled
            fill.gradient.colors = [line.color.opacity(0.35).cg, line.color.opacity(0.02).cg]
            if let first = points.first, let last = points.last, line.filled {
                let area = CGMutablePath()
                area.addPath(path)
                area.addLine(to: CGPoint(x: last.x, y: 0))
                area.addLine(to: CGPoint(x: first.x, y: 0))
                area.closeSubpath()
                fill.mask.path = area
            }
        }
        for extra in lines.count..<lineLayers.count {
            lineLayers[extra].path = nil
            fillLayers[extra].gradient.isHidden = true
        }
    }

    /// A curve through every point (Catmull-Rom), kept inside the chart.
    private func smoothPath(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = p.first else { return path }
        path.move(to: first)
        guard p.count > 2 else {
            p.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        let h = bounds.height
        for i in 0..<(p.count - 1) {
            let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: min(max(p1.y + (p2.y - p0.y) / 6, 0), h))
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: min(max(p2.y - (p3.y - p1.y) / 6, 0), h))
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

struct SmoothChart: NSViewRepresentable {
    let lines: [ChartLayerView.Line]
    let top: Double
    let stamp: Date?
    var slots = 81
    var interval = 1.5

    func makeNSView(context: Context) -> ChartLayerView {
        let view = ChartLayerView()
        view.slots = slots
        view.interval = interval
        return view
    }

    func updateNSView(_ view: ChartLayerView, context: Context) {
        view.update(lines: lines, top: top, stamp: stamp)
    }
}

/// A round number at or above `value`: 1, 2 or 5 times a power of ten. Keeps a chart's
/// scale steady instead of changing with every sample.
func niceCeiling(_ value: Double) -> Double {
    guard value > 0 else { return 1 }
    let power = pow(10, floor(log10(value)))
    for step in [1.0, 2, 5, 10] where step * power >= value { return step * power }
    return 10 * power
}
