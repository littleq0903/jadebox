import AppKit
import SwiftUI

/// Design tokens from the chosen Juice direction (design/juice-3/index.html).
enum Theme {
    static let panel = Color(hex: 0x2E2D2B, opacity: 0.94)
    static let rule = Color(hex: 0x484744)
    static let title = Color(hex: 0xEEEEEE)
    static let name = Color(hex: 0xD5D5D3)
    static let detail = Color(hex: 0x9C9C99)

    static let fieldLabel = Color(hex: 0x686865)
    static let fieldValue = Color(hex: 0xC6C6C2)
    static let copyGlyph = Color(hex: 0x8C8C89)

    static let ready = Color(hex: 0x62BD84)
    static let busy = Color(hex: 0xA4956E)
    static let stopped = Color(hex: 0x686865)
    static let danger = Color(hex: 0xC6766F)

    static let stopText = Color(hex: 0xE2A29C)
    static let startText = Color(hex: 0x8CD6A7)

    static let metricLabel = Color(hex: 0x747470)
    static let metricValue = Color(hex: 0xE3E3DF)
    static let metricUnit = Color(hex: 0x6B6B67)
    static let sparkGrid = Color(hex: 0x3D3C39)
    static let decodeLine = Color(hex: 0x7096B3)
    static let prefillLine = Color(hex: 0xA4956E)

    static let switchTrack = Color(hex: 0x5A5956)
    static let switchKnob = Color(hex: 0xDDDDDD)
    static let muted = Color(hex: 0x999999)
    static let logBg = Color(hex: 0x121211, opacity: 0.72)

    /// 10.5pt medium caps with 0.04em tracking.
    static func label(_ text: String, color: Color = Theme.fieldLabel) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .medium))
            .tracking(0.42)
            .foregroundStyle(color)
    }

    static var logo: NSImage? {
        let url = Bundle.main.url(forResource: "instabox", withExtension: "png")
            ?? ProcessInfo.processInfo.environment["JADEBAR_LOGO"].map(URL.init(fileURLWithPath:))
        return url.flatMap(NSImage.init(contentsOf:))
    }
}

/// View-local flag (this toolchain has no @State macro plugin).
final class Flag: ObservableObject {
    @Published var on = false
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Row with the panel's hairline rule underneath.
struct Ruled: ViewModifier {
    var h: CGFloat = 14, v: CGFloat = 11
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, h).padding(.vertical, v)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }
}

extension View {
    func ruled(h: CGFloat = 14, v: CGFloat = 11) -> some View { modifier(Ruled(h: h, v: v)) }
}

/// Small text button: hover background, optional danger tint.
struct SecButton: View {
    var icon: String
    var title: String? = nil
    var danger = false
    var action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if icon == "prompt" { PromptGlyph().frame(width: 13, height: 13) }
                else { Image(systemName: icon).font(.system(size: 11, weight: .medium)) }
                if let title { Text(title).font(.system(size: 11.5, weight: .medium)) }
            }
            .padding(.horizontal, 8).frame(height: 26)
            .foregroundStyle(hover.on ? (danger ? Theme.stopText : Theme.title) : Theme.detail)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(hover.on ? (danger ? Theme.danger.opacity(0.16) : .white.opacity(0.07)) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
        .animation(.easeOut(duration: 0.13), value: hover.on)
    }
}

/// ">_" terminal glyph from the design (24-unit viewBox).
struct PromptGlyph: View {
    var body: some View {
        GeometryReader { g in
            let k = g.size.width / 24
            Path { p in
                p.move(to: CGPoint(x: 4 * k, y: 17 * k))
                p.addLine(to: CGPoint(x: 10 * k, y: 11 * k))
                p.addLine(to: CGPoint(x: 4 * k, y: 5 * k))
                p.move(to: CGPoint(x: 12 * k, y: 19 * k))
                p.addLine(to: CGPoint(x: 20 * k, y: 19 * k))
            }
            .stroke(.foreground, style: StrokeStyle(lineWidth: 1.75 * k * 1.1, lineCap: .round, lineJoin: .round))
        }
    }
}

/// 24pt icon button (copy, save, close).
struct GlyphButton: View {
    var icon: String
    var tint: Color = Theme.copyGlyph
    var action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 24, height: 24)
                .foregroundStyle(hover.on && tint == Theme.copyGlyph ? Theme.title : tint)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover.on ? .white.opacity(0.07) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
        .animation(.easeOut(duration: 0.14), value: hover.on)
    }
}

/// 28 x 16 switch.
struct MiniSwitch: View {
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Theme.ready : Theme.switchTrack)
                Circle().fill(Theme.switchKnob)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                    .padding(1)
            }
            .frame(width: 28, height: 16)
        }
        .buttonStyle(.plain)
        .animation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.18), value: isOn)
    }
}

/// Speed sparkline over a 44pt-high grid, drawn in on appear.
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var delay: Double
    @StateObject private var drawn = Flag()

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, hgt = g.size.height
            ZStack {
                Path { p in
                    for y in [6.0, 17, 28, 39] {
                        p.move(to: CGPoint(x: 0, y: y / 44 * hgt))
                        p.addLine(to: CGPoint(x: w, y: y / 44 * hgt))
                    }
                }
                .stroke(Theme.sparkGrid, lineWidth: 1)
                if values.count > 1 {
                    line(w: w, h: hgt)
                        .trim(from: 0, to: drawn.on ? 1 : 0)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(height: 44)
        .onAppear {
            withAnimation(.timingCurve(0.22, 0.8, 0.25, 1, duration: 0.7).delay(delay)) { drawn.on = true }
        }
    }

    private func line(w: CGFloat, h: CGFloat) -> Path {
        let lo = values.min() ?? 0, hi = values.max() ?? 0
        let span = max(hi - lo, hi * 0.15, 1)
        let base = lo - (span - (hi - lo)) / 2
        return Path { p in
            for (i, v) in values.enumerated() {
                let x = 2 + CGFloat(i) / CGFloat(values.count - 1) * (w - 4)
                let y = (36 - (v - base) / span * 26) / 44 * h
                i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
            }
        }
    }
}

/// 7pt status dot with a soft ring; pulses while the box is busy.
struct StatusDot: View {
    var phase: Phase

    var body: some View {
        let c = Color(phase.color)
        TimelineView(.animation(paused: !phase.isTransitional)) { t in
            let pulse = phase.isTransitional
                ? 0.725 + 0.275 * cos(t.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.4) : 1
            Circle().fill(c)
                .frame(width: 7, height: 7)
                .background(Circle().fill(c.opacity(ringed ? 0.17 : 0)).frame(width: 13, height: 13))
                .opacity(pulse)
        }
        .frame(width: 7, height: 7)
    }

    private var ringed: Bool { ![.stopped, .absent, .unknown].contains(phase) }
}
