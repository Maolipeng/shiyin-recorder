import AppKit
import SwiftUI

enum RecorderStyle {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    // Surfaces
    static let railBackground = dynamic(
        light: NSColor(srgbRed: 0.957, green: 0.961, blue: 0.973, alpha: 1),
        dark: NSColor(srgbRed: 0.106, green: 0.114, blue: 0.137, alpha: 1)
    )
    static let canvasBackground = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.078, green: 0.086, blue: 0.102, alpha: 1)
    )
    static let controlSurface = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.141, green: 0.153, blue: 0.188, alpha: 1)
    )
    static let wellSurface = dynamic(
        light: NSColor(srgbRed: 0.957, green: 0.965, blue: 0.976, alpha: 1),
        dark: NSColor(srgbRed: 0.133, green: 0.149, blue: 0.188, alpha: 1)
    )
    static let segmentedTrack = dynamic(
        light: NSColor(srgbRed: 0.925, green: 0.933, blue: 0.949, alpha: 1),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.075)
    )
    static let segmentedThumb = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.20, green: 0.216, blue: 0.263, alpha: 1)
    )
    static let dockBackground = dynamic(
        light: NSColor(srgbRed: 0.988, green: 0.992, blue: 1, alpha: 0.94),
        dark: NSColor(srgbRed: 0.102, green: 0.114, blue: 0.141, alpha: 0.94)
    )

    // Borders & Interactive Tints
    static let hairline = dynamic(
        light: NSColor(srgbRed: 0.059, green: 0.09, blue: 0.165, alpha: 0.085),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09)
    )
    static let controlBorder = dynamic(
        light: NSColor(srgbRed: 0.059, green: 0.09, blue: 0.165, alpha: 0.11),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
    )
    static let rowHover = dynamic(
        light: NSColor(srgbRed: 0.059, green: 0.09, blue: 0.165, alpha: 0.036),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.045)
    )
    static let rowSelected = dynamic(
        light: NSColor(srgbRed: 0.898, green: 0.259, blue: 0.306, alpha: 0.075),
        dark: NSColor(srgbRed: 0.941, green: 0.310, blue: 0.357, alpha: 0.13)
    )
    static let pillBackground = dynamic(
        light: NSColor(srgbRed: 0.059, green: 0.09, blue: 0.165, alpha: 0.055),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.075)
    )
    static let pillActiveBackground = dynamic(
        light: NSColor(srgbRed: 0.118, green: 0.141, blue: 0.20, alpha: 1),
        dark: NSColor(srgbRed: 0.949, green: 0.957, blue: 0.973, alpha: 1)
    )
    static let pillActiveForeground = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.078, green: 0.086, blue: 0.102, alpha: 1)
    )
    static let stopBackground = dynamic(
        light: NSColor(srgbRed: 0.118, green: 0.141, blue: 0.20, alpha: 1),
        dark: NSColor(srgbRed: 0.937, green: 0.949, blue: 0.969, alpha: 1)
    )
    static let stopForeground = dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 0.078, green: 0.086, blue: 0.102, alpha: 1)
    )

    // Accents & Status
    static let record = dynamic(
        light: NSColor(srgbRed: 0.898, green: 0.259, blue: 0.306, alpha: 1),
        dark: NSColor(srgbRed: 0.941, green: 0.310, blue: 0.357, alpha: 1)
    )
    static let recordTop = Color(red: 0.933, green: 0.298, blue: 0.345)
    static let recordBottom = Color(red: 0.871, green: 0.212, blue: 0.263)
    static let recordSoft = dynamic(
        light: NSColor(srgbRed: 0.898, green: 0.259, blue: 0.306, alpha: 0.12),
        dark: NSColor(srgbRed: 0.941, green: 0.310, blue: 0.357, alpha: 0.18)
    )
    static let accent = record
    static let signal = Color(red: 0.96, green: 0.36, blue: 0.41)
    static let modeBlue = dynamic(
        light: NSColor(srgbRed: 0.106, green: 0.455, blue: 0.949, alpha: 1),
        dark: NSColor(srgbRed: 0.161, green: 0.494, blue: 1, alpha: 1)
    )
    static let ok = dynamic(
        light: NSColor(srgbRed: 0.118, green: 0.62, blue: 0.353, alpha: 1),
        dark: NSColor(srgbRed: 0.204, green: 0.78, blue: 0.349, alpha: 1)
    )
    static let warn = dynamic(
        light: NSColor(srgbRed: 0.851, green: 0.51, blue: 0.094, alpha: 1),
        dark: NSColor(srgbRed: 1, green: 0.624, blue: 0.039, alpha: 1)
    )
    static let waveIdle = dynamic(
        light: NSColor(srgbRed: 0.09, green: 0.102, blue: 0.129, alpha: 0.18),
        dark: NSColor(srgbRed: 0.949, green: 0.957, blue: 0.973, alpha: 0.22)
    )
}

/// Signature Midnight-Navy Velvet Acoustic Card backdrop shared by the Hero Monitor and Trim Editor.
struct AcousticHeroBackdrop: View {
    var isRecording: Bool = false
    var cornerRadius: CGFloat = 18

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.153, green: 0.216, blue: 0.329),
                    Color(red: 0.102, green: 0.145, blue: 0.231),
                    Color(red: 0.078, green: 0.110, blue: 0.180)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.28, green: 0.45, blue: 0.72).opacity(0.34), .clear],
                center: UnitPoint(x: 0.16, y: 0.06),
                startRadius: 4,
                endRadius: 210
            )
            RadialGradient(
                colors: [
                    (isRecording
                        ? Color(red: 0.92, green: 0.27, blue: 0.33).opacity(0.28)
                        : Color(red: 0.18, green: 0.32, blue: 0.56).opacity(0.36)),
                    .clear
                ],
                center: isRecording ? UnitPoint(x: 0.84, y: 0.12) : UnitPoint(x: 0.86, y: 0.94),
                startRadius: 6,
                endRadius: 190
            )
            Canvas { context, size in
                var ribbon1 = Path()
                ribbon1.move(to: CGPoint(x: 0, y: size.height * 0.64))
                ribbon1.addCurve(
                    to: CGPoint(x: size.width * 0.66, y: size.height * 0.58),
                    control1: CGPoint(x: size.width * 0.24, y: size.height * 0.44),
                    control2: CGPoint(x: size.width * 0.42, y: size.height * 0.78)
                )
                ribbon1.addCurve(
                    to: CGPoint(x: size.width, y: size.height * 0.48),
                    control1: CGPoint(x: size.width * 0.82, y: size.height * 0.45),
                    control2: CGPoint(x: size.width * 0.92, y: size.height * 0.52)
                )
                ribbon1.addLine(to: CGPoint(x: size.width, y: size.height))
                ribbon1.addLine(to: CGPoint(x: 0, y: size.height))
                ribbon1.closeSubpath()
                context.fill(
                    ribbon1,
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.54, green: 0.72, blue: 1).opacity(0.11), .clear]),
                        startPoint: CGPoint(x: 0, y: size.height * 0.45),
                        endPoint: CGPoint(x: size.width, y: size.height)
                    )
                )

                var ribbon2 = Path()
                ribbon2.move(to: CGPoint(x: 0, y: size.height * 0.76))
                ribbon2.addCurve(
                    to: CGPoint(x: size.width * 0.76, y: size.height * 0.70),
                    control1: CGPoint(x: size.width * 0.28, y: size.height * 0.88),
                    control2: CGPoint(x: size.width * 0.50, y: size.height * 0.56)
                )
                ribbon2.addCurve(
                    to: CGPoint(x: size.width, y: size.height * 0.66),
                    control1: CGPoint(x: size.width * 0.88, y: size.height * 0.76),
                    control2: CGPoint(x: size.width * 0.96, y: size.height * 0.68)
                )
                ribbon2.addLine(to: CGPoint(x: size.width, y: size.height))
                ribbon2.addLine(to: CGPoint(x: 0, y: size.height))
                ribbon2.closeSubpath()
                context.fill(
                    ribbon2,
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.44, green: 0.64, blue: 1).opacity(0.085), .clear]),
                        startPoint: CGPoint(x: size.width, y: size.height * 0.55),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isRecording ? 0.24 : 0.16),
                            Color.white.opacity(0.05)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(
            color: (isRecording
                ? Color(red: 0.898, green: 0.259, blue: 0.306).opacity(0.18)
                : Color(red: 0.07, green: 0.11, blue: 0.19).opacity(0.20)),
            radius: 16,
            x: 0,
            y: 8
        )
    }
}

struct AppBrandBadge: View {
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.188, green: 0.258, blue: 0.392),
                            Color(red: 0.114, green: 0.161, blue: 0.258),
                            Color(red: 0.067, green: 0.094, blue: 0.161)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    Circle()
                        .fill(RecorderStyle.record.opacity(0.28))
                        .blur(radius: size * 0.22)
                        .frame(width: size * 0.65, height: size * 0.65)
                )
                .overlay(
                    Circle()
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                        .frame(width: size * 0.76, height: size * 0.76)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
                .shadow(color: Color(red: 0.05, green: 0.08, blue: 0.16).opacity(0.32), radius: 4, x: 0, y: 2)

            HStack(spacing: size * 0.065) {
                badgeBar(width: size * 0.085, height: size * 0.20, crimson: false)
                badgeBar(width: size * 0.085, height: size * 0.38, crimson: false)
                badgeBar(width: size * 0.105, height: size * 0.56, crimson: true)
                badgeBar(width: size * 0.085, height: size * 0.38, crimson: false)
                badgeBar(width: size * 0.085, height: size * 0.20, crimson: false)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func badgeBar(width: CGFloat, height: CGFloat, crimson: Bool) -> some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: crimson
                        ? [Color(red: 1.0, green: 0.48, blue: 0.50), RecorderStyle.recordBottom]
                        : [.white, Color(red: 0.84, green: 0.89, blue: 0.96)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: width, height: height)
            .shadow(color: crimson ? RecorderStyle.record.opacity(0.55) : .clear, radius: 2, x: 0, y: 0.5)
    }
}

struct HeroWaveformView: View {
    let bars: [Float]
    let isRecording: Bool
    var barCountLimit: Int? = nil

    var body: some View {
        Canvas { context, size in
            let source = bars
            let count = max(1, barCountLimit.map { min($0, source.count) } ?? source.count)
            let mid = CGFloat(count - 1) / 2
            let step = size.width / CGFloat(count)
            let barWidth = max(2, step * 0.46)
            for index in 0..<count {
                let sourceIndex = source.isEmpty ? 0 : min(source.count - 1, index * source.count / count)
                let dist = mid > 0 ? abs(CGFloat(index) - mid) / mid : 0
                let bell = exp(-dist * dist * 3.0)
                let idleHeight = 0.14 + 0.56 * bell * (0.62 + 0.38 * abs(sin(Double(index) * 0.65)))
                let normalized = isRecording ? CGFloat(source[sourceIndex]) : idleHeight
                let barHeight = max(3, normalized * (size.height - 4))
                let x = CGFloat(index) * step + (step - barWidth) / 2
                let y = (size.height - barHeight) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let alpha = 0.24 + (1 - dist) * (isRecording ? 0.74 : 0.62)
                let color = isRecording
                    ? Color(red: 0.75 + 0.25 * (1 - dist), green: 0.85 - 0.14 * dist, blue: 1, opacity: alpha)
                    : Color(red: 0.69, green: 0.84, blue: 1, opacity: alpha)
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color))
            }
        }
    }
}

extension View {
    @ViewBuilder
    func recorderProminent() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }
}
