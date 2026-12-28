// Draws the MacDoc app icon (a disk ring chart with a doctor's cross) and writes
// AppIcon.png and AppIcon.icns. Run: icon/make-icon.sh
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
            // A solid disc behind the ring, so the middle reads clearly at small sizes.
            Circle().fill(Color(red: 0.13, green: 0.08, blue: 0.30)).frame(width: 410, height: 410)
            // Free space: a faint track.
            Arc(start: 0.868, end: 0.992, inner: 205, outer: 330).fill(.white.opacity(0.16)).frame(width: 1024, height: 1024)
            ForEach(0..<segments.count, id: \.self) { i in
                let s = segments[i]
                Arc(start: s.0 + 0.008, end: s.1 - 0.008, inner: 205, outer: 330)
                    .fill(LinearGradient(colors: [s.2, s.3], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 1024, height: 1024)
            }
            // A doctor's cross in the middle: MacDoc looks after your Mac.
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).frame(width: 92, height: 250)
                RoundedRectangle(cornerRadius: 26, style: .continuous).frame(width: 250, height: 92)
            }
            .foregroundStyle(LinearGradient(colors: [.white, Color(red: 0.86, green: 0.93, blue: 1.0)], startPoint: .top, endPoint: .bottom))
        }
        .frame(width: 1024, height: 1024)
    }
}

@main
struct Main {
    @MainActor static func main() {
        let out = CommandLine.arguments[1]
        let pixels = Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1024")!
        let renderer = ImageRenderer(content: Icon())
        renderer.scale = pixels / 1024
        renderer.isOpaque = false
        let rep = NSBitmapImageRep(data: renderer.nsImage!.tiffRepresentation!)!
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    }
}
