import Accelerate
import AVFoundation
import SwiftUI

struct TrimWaveform: View {
    enum Edge {
        case start, end

        var title: String { self == .start ? "起点" : "终点" }
    }

    let peaks: [Float]?
    let duration: TimeInterval
    let selection: ClosedRange<TimeInterval>
    let playhead: TimeInterval
    var bookmarks: [RecordingBookmark] = []
    let accent: Color
    let seek: (TimeInterval, Bool) -> Void
    let setEdge: (Edge, TimeInterval, Bool) -> Void

    @State private var dragOrigin: TimeInterval?
    private let inset: CGFloat = 14
    private let trackHeight: CGFloat = 112

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - inset * 2)
                let left = x(for: selection.lowerBound, width: width)
                let right = x(for: selection.upperBound, width: width)
                let cursor = x(for: playhead, width: width)
                ZStack(alignment: .topLeading) {
                    AcousticHeroBackdrop(isRecording: false, cornerRadius: 14)
                        .padding(.horizontal, inset)
                        .allowsHitTesting(false)

                    track(left: left, right: right)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimWaveform"))
                            .onChanged { seek(time(at: $0.location.x, width: width), false) }
                            .onEnded { seek(time(at: $0.location.x, width: width), true) })
                        .accessibilityHidden(true)

                    if peaks == nil {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                            .accessibilityLabel("正在读取波形")
                    }

                    playheadMarker(x: cursor)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    let targetWidth = min(30, max(16, right - left))
                    handle(.start, x: left, width: width, targetWidth: targetWidth)
                    handle(.end, x: right, width: width, targetWidth: targetWidth)
                }
                .coordinateSpace(name: "trimWaveform")
            }
            .frame(height: trackHeight)

            HStack {
                ForEach(0..<5) { tick in
                    if tick > 0 { Spacer(minLength: 0) }
                    Text(trimTime(duration * Double(tick) / 4, precision: false))
                }
            }
            .padding(.horizontal, inset)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    private func track(left: CGFloat, right: CGFloat) -> some View {
        Canvas { context, size in
            let visible = CGRect(x: inset, y: 0, width: max(1, size.width - inset * 2), height: size.height)
            context.clip(to: Path(roundedRect: visible, cornerRadius: 14))

            let selected = CGRect(x: left, y: 0, width: max(0, right - left), height: size.height)
            context.fill(Path(selected), with: .color(Color(red: 0.94, green: 0.31, blue: 0.36).opacity(0.18)))

            var guides = Path()
            for tick in 1..<4 {
                let x = visible.minX + visible.width * CGFloat(tick) / 4
                guides.move(to: CGPoint(x: x, y: 8))
                guides.addLine(to: CGPoint(x: x, y: size.height - 8))
            }
            context.stroke(guides, with: .color(.white.opacity(0.10)), lineWidth: 1)

            var selectedBars = Path()
            var otherBars = Path()
            if let peaks, !peaks.isEmpty {
                let count = min(peaks.count, max(1, Int(visible.width / 3.2)))
                let step = visible.width / CGFloat(count)
                let barWidth = max(1.5, step * 0.56)
                for index in 0..<count {
                    let first = index * peaks.count / count
                    let last = (index + 1) * peaks.count / count
                    let peak = peaks[first..<last].max() ?? 0
                    let height = max(3, CGFloat(pow(peak, 0.52)) * (size.height - 22))
                    let x = visible.minX + (CGFloat(index) + 0.5) * step
                    let bar = CGRect(x: x - barWidth / 2, y: (size.height - height) / 2, width: barWidth, height: height)
                    if x >= left && x <= right {
                        selectedBars.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.5, height: 1.5))
                    } else {
                        otherBars.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.5, height: 1.5))
                    }
                }
            }
            context.fill(otherBars, with: .color(Color(red: 0.69, green: 0.84, blue: 1).opacity(0.32)))
            context.fill(selectedBars, with: .color(Color(red: 1, green: 0.56, blue: 0.60).opacity(0.95)))

            var outline = Path()
            outline.move(to: CGPoint(x: left, y: 1.5))
            outline.addLine(to: CGPoint(x: right, y: 1.5))
            outline.move(to: CGPoint(x: left, y: size.height - 1.5))
            outline.addLine(to: CGPoint(x: right, y: size.height - 1.5))
            context.stroke(outline, with: .color(accent), lineWidth: 2.5)

            // Draw amber bookmark pins on the trim waveform
            if duration > 0, !bookmarks.isEmpty {
                let amber = Color(red: 1, green: 0.76, blue: 0.28)
                for mark in bookmarks {
                    let ratio = min(1, max(0, mark.time / duration))
                    let mx = visible.minX + CGFloat(ratio) * visible.width
                    var line = Path()
                    line.move(to: CGPoint(x: mx, y: 6))
                    line.addLine(to: CGPoint(x: mx, y: size.height - 6))
                    context.stroke(line, with: .color(amber.opacity(0.85)), lineWidth: 1.5)
                    let dot = CGRect(x: mx - 3, y: 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: dot), with: .color(amber))
                }
            }
        }
    }

    private func handle(_ edge: Edge, x: CGFloat, width: CGFloat, targetWidth: CGFloat) -> some View {
        let value = edge == .start ? selection.lowerBound : selection.upperBound
        return ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(accent)
                .frame(width: 13)
                .shadow(color: accent.opacity(0.45), radius: 6, x: 0, y: 0)
            HStack(spacing: 2) {
                ForEach(0..<2, id: \.self) { _ in
                    Capsule().fill(.white.opacity(0.92)).frame(width: 1.25, height: 18)
                }
            }
        }
        .frame(width: targetWidth, height: trackHeight)
        .contentShape(Rectangle())
        .position(x: x, y: trackHeight / 2)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimWaveform"))
            .onChanged { drag in
                let origin = dragOrigin ?? value
                dragOrigin = origin
                setEdge(edge, origin + Double(drag.translation.width / width) * duration, false)
            }
            .onEnded { drag in
                let origin = dragOrigin ?? value
                dragOrigin = nil
                setEdge(edge, origin + Double(drag.translation.width / width) * duration, true)
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("裁剪\(edge.title)")
        .accessibilityValue(trimTime(value))
        .accessibilityHint("调整后从切点试听")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setEdge(edge, value + 0.25, true)
            case .decrement: setEdge(edge, value - 0.25, true)
            @unknown default: break
            }
        }
    }

    private func playheadMarker(x: CGFloat) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "triangle.fill")
                .font(.system(size: 8))
                .rotationEffect(.degrees(180))
            Rectangle().frame(width: 1.5)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
        .frame(height: trackHeight)
        .position(x: x, y: trackHeight / 2)
    }

    private func x(for time: TimeInterval, width: CGFloat) -> CGFloat {
        inset + CGFloat(time / duration) * width
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        min(1, max(0, Double((x - inset) / width))) * duration
    }
}

func trimTime(_ time: TimeInterval, precision: Bool = true) -> String {
    let ticks = max(0, Int((time * 100).rounded(.down)))
    let total = ticks / 100
    let clock = total >= 3600
        ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        : String(format: "%02d:%02d", total / 60, total % 60)
    return precision ? clock + String(format: ".%02d", ticks % 100) : clock
}

/// Parses either `MM:SS.cc`, `HH:MM:SS.cc`, or plain seconds like `84.5`.
func parseTrimTime(_ raw: String) -> TimeInterval? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let direct = Double(trimmed), direct.isFinite, direct >= 0 {
        return direct
    }
    let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    if parts.count == 2 {
        guard let minutes = Double(parts[0]), let seconds = Double(parts[1]),
              minutes >= 0, seconds >= 0, seconds < 60 else { return nil }
        return minutes * 60 + seconds
    } else {
        guard let hours = Double(parts[0]), let minutes = Double(parts[1]), let seconds = Double(parts[2]),
              hours >= 0, minutes >= 0, minutes < 60, seconds >= 0, seconds < 60 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}

enum WaveformReader {
    static func peaks(for url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let length = file.length
        guard length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768) else { return [] }
        let count = min(800, length)
        var peaks = [Float](repeating: 0, count: Int(count))
        let channels = Int(file.processingFormat.channelCount)
        while file.framePosition < length {
            try Task.checkCancellation()
            let base = file.framePosition
            let frames = AVAudioFrameCount(min(length - base, Int64(buffer.frameCapacity)))
            try file.read(into: buffer, frameCount: frames)
            guard let samples = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            let last = min(length, base + Int64(buffer.frameLength))
            var current = base
            while current < last {
                let bucket = current * count / length
                let boundary = ((bucket + 1) * length + count - 1) / count
                let next = min(last, boundary)
                for channel in 0..<channels {
                    var peak: Float = 0
                    vDSP_maxmgv(samples[channel] + Int(current - base), 1, &peak, vDSP_Length(next - current))
                    peaks[Int(bucket)] = max(peaks[Int(bucket)], peak)
                }
                current = next
            }
        }
        let scale = max(0.01, peaks.max() ?? 1)
        return peaks.map { min(1, $0 / scale) }
    }
}
