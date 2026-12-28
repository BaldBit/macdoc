// Draws the app icon (1024 px) and writes AppIcon.icns. Run: icon/make-icon.sh
import AppKit
import SwiftUI

struct Arc: Shape {
    let start: Double, end: Double, inner: CGFloat, outer: CGFloat
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let a0 = Angle.degrees(start * 360 - 90), a1 = Angle.degrees(end * 360 - 90)
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// A four-pointed sparkle.
struct Sparkle: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY), w = r.width / 2, k = w * 0.22
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + w), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - w), control: CGPoint(x: c.x - k, y: c.y - k))
        return p
    }
}

struct Icon: View {
    let segments: [(Double, Double, Color, Color)] = [
        (0.00, 0.38, Color(red: 0.86, green: 0.30, blue: 1.00), Color(red: 0.62, green: 0.20, blue: 0.95)),
        (0.38, 0.60, Color(red: 0.22, green: 0.62, blue: 1.00), Color(red: 0.10, green: 0.42, blue: 0.95)),
        (0.60, 0.76, Color(red: 0.20, green: 0.90, blue: 0.90), Color(red: 0.05, green: 0.65, blue: 0.75)),
        (0.76, 0.86, Color(red: 1.00, green: 0.45, blue: 0.62), Color(red: 0.90, green: 0.25, blue: 0.45)),
    ]

    var body: some View {
        ZStack {
            // macOS icon grid: an 824 px rounded square inside 1024, with a soft shadow.
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.12, blue: 0.42), Color(red: 0.07, green: 0.05, blue: 0.18)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 4))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 18)
            // Glow behind the ring.
            Circle().fill(RadialGradient(colors: [Color.purple.opacity(0.55), .clear], center: .center, startRadius: 40, endRadius: 360))
                .frame(width: 720, height: 720)
            // Free space: a faint track.
            Arc(start: 0.875, end: 0.985, inner: 205, outer: 330).fill(.white.opacity(0.13)).frame(width: 1024, height: 1024)
            ForEach(0..<segments.count, id: \.self) { i in
                let s = segments[i]
                Arc(start: s.0 + 0.008, end: s.1 - 0.008, inner: 205, outer: 330)
                    .fill(LinearGradient(colors: [s.2, s.3], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 1024, height: 1024)
                    .shadow(color: s.2.opacity(0.5), radius: 16)
            }
            // Sparkles in the middle: a tidy disk.
            Sparkle().fill(LinearGradient(colors: [.white, Color(red: 1, green: 0.92, blue: 0.6)], startPoint: .top, endPoint: .bottom))
                .frame(width: 220, height: 220)
                .shadow(color: .yellow.opacity(0.7), radius: 24)
            Sparkle().fill(.white.opacity(0.9)).frame(width: 74, height: 74).offset(x: 102, y: -96)
        }
        .frame(width: 1024, height: 1024)
    }
}

@main
struct Main {
    @MainActor static func main() {
        let out = CommandLine.arguments[1]
        let renderer = ImageRenderer(content: Icon())
        renderer.scale = 1
        renderer.isOpaque = false
        let rep = NSBitmapImageRep(data: renderer.nsImage!.tiffRepresentation!)!
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    }
}
