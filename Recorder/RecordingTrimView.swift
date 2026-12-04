import AVFoundation
import Combine
import SwiftUI

struct RecordingTrimView: View {
    let recording: RecorderModel.Recording
    let destination: URL
    var bookmarks: [RecordingBookmark] = []
    let didSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingField: TrimWaveform.Edge?
    @State private var player: AVAudioPlayer?
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var startDraft = ""
    @State private var endDraft = ""
    @State private var playhead = 0.0
    @State private var previewEnd: TimeInterval?
    @State private var peaks: [Float]?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private let clock = Timer.publish(every: 0.04, on: .main, in: .common).autoconnect()

    private var minimumSpan: TimeInterval { min(0.10, duration / 2) }
    private var isPlaying: Bool { previewEnd != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("裁剪录音")
                        .font(.system(size: 18, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(duration > 0 ? "\(recording.title)（总长 \(trimTime(duration, precision: false))）" : recording.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("另存副本 · 保留原文件")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RecorderStyle.pillBackground, in: Capsule())
            }

            if duration > 0 {
                VStack(spacing: 14) {
                    TrimWaveform(peaks: peaks, duration: duration, selection: start...end, playhead: playhead,
                                 bookmarks: bookmarks, accent: RecorderStyle.record, seek: seek, setEdge: setEdge)

                    if !bookmarks.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(bookmarks) { mark in
                                    Button {
                                        seek(min(duration, mark.time), true)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "flag.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(RecorderStyle.warn)
                                            Text(mark.timestamp)
                                                .font(.system(size: 11, weight: .semibold))
                                                .monospacedDigit()
                                            if !mark.note.isEmpty {
                                                Text(mark.note)
                                                    .font(.system(size: 11))
                                                    .lineLimit(1)
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(RecorderStyle.pillBackground, in: Capsule())
                                        .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("设为裁剪起点") { setEdge(.start, mark.time, true) }
                                        Button("设为裁剪终点") { setEdge(.end, mark.time, true) }
                                    }
                                    .help("点击从 \(mark.timestamp) 试听，右键可设为起点或终点")
                                }
                            }
                        }
                    }

                    HStack(spacing: 14) {
                        timeField(.start, draft: $startDraft)
                        timeField(.end, draft: $endDraft)
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("选段时长")
                                .foregroundStyle(.secondary)
                                .font(.system(size: 11))
                            Text(trimTime(end - start))
                                .font(.system(size: 14, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(RecorderStyle.record)
                                .accessibilityLabel("选段时长 \(trimTime(end - start))")
                        }
                    }
                }
                .disabled(isSaving)

                Text("拖动两侧手柄调整范围，松手后自动试听切点；点击波形跳转播放位置，按空格试听选段。")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11.5))
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(RecorderStyle.warn)
            }

            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            HStack(spacing: 10) {
                Button(action: togglePreview) {
                    Label(isPlaying ? "停止试听" : "试听选段", systemImage: isPlaying ? "stop.fill" : "play.fill")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(end <= start || isSaving)
                .help("试听选段（空格）")

                Text(trimTime(playhead))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("播放位置 \(trimTime(playhead))")

                Spacer()

                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)

                Button(isSaving ? "保存中…" : "另存裁剪副本", action: save)
                    .recorderProminent()
                    .tint(RecorderStyle.record)
                    .keyboardShortcut(.defaultAction)
                    .disabled(end <= start || isSaving)
            }
        }
        .padding(22)
        .frame(width: 600)
        .background {
            if editingField == nil && !isSaving && end > start {
                Button("") { togglePreview() }
                    .keyboardShortcut(.space, modifiers: [])
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear(perform: open)
        .onDisappear(perform: stopPreview)
        .task { await loadWaveform() }
        .onReceive(clock) { _ in updatePlayhead() }
    }

    private func timeField(_ edge: TrimWaveform.Edge, draft: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(edge.title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField(edge.title, text: draft)
                .labelsHidden()
                .accessibilityLabel("\(edge.title)时间")
                .textFieldStyle(.roundedBorder)
                .focused($editingField, equals: edge)
                .onSubmit {
                    _ = applyDrafts()
                    editingField = nil
                }
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 96)
        }
    }

    private func open() {
        do {
            let audio = try AVAudioPlayer(contentsOf: recording.url)
            guard audio.duration.isFinite, audio.duration > 0 else { throw RecordingError("录音中没有可以裁剪的内容。") }
            duration = audio.duration
            end = audio.duration
            player = audio
            syncDrafts()
        } catch {
            errorMessage = "无法打开录音。\(error.localizedDescription)"
        }
    }

    private func loadWaveform() async {
        let url = recording.url
        let reader = Task.detached(priority: .userInitiated) { try WaveformReader.peaks(for: url) }
        let result = await withTaskCancellationHandler {
            try? await reader.value
        } onCancel: {
            reader.cancel()
        }
        if !Task.isCancelled { peaks = result ?? [] }
    }

    private func setEdge(_ edge: TrimWaveform.Edge, _ time: TimeInterval, _ audition: Bool) {
        guard time.isFinite, duration > 0, !isSaving else { return }
        switch edge {
        case .start:
            start = min(max(0, time), max(0, end - minimumSpan))
            seek(start, audition)
        case .end:
            end = max(min(duration, time), min(duration, start + minimumSpan))
            seek(end, audition)
        }
        syncDrafts()
    }

    private func syncDrafts() {
        startDraft = trimTime(start)
        endDraft = trimTime(end)
    }

    private func applyDrafts() -> Bool {
        var lower = start
        var upper = end
        if startDraft != trimTime(start) {
            guard let parsed = parseTrimTime(startDraft) else {
                errorMessage = "请输入有效起点时间（例如 01:24.50 或秒数 84.5）。"
                return false
            }
            lower = parsed
        }
        if endDraft != trimTime(end) {
            guard let parsed = parseTrimTime(endDraft) else {
                errorMessage = "请输入有效终点时间（例如 02:10.00 或秒数 130）。"
                return false
            }
            upper = parsed
        }
        guard lower.isFinite, upper.isFinite, lower >= 0, upper <= duration,
              upper - lower >= minimumSpan - 0.000001 else {
            errorMessage = "请在录音时长内选择有效的裁剪范围。"
            return false
        }
        start = lower
        end = upper
        syncDrafts()
        errorMessage = nil
        return true
    }

    private func seek(_ time: TimeInterval, _ audition: Bool) {
        guard !isSaving else { return }
        stopPreview()
        playhead = time
        if audition { play(from: time, to: min(duration, time + 3)) }
    }

    private func togglePreview() {
        if isPlaying { stopPreview() } else if applyDrafts() { play(from: start, to: end) }
    }

    private func play(from time: TimeInterval, to limit: TimeInterval) {
        guard let player, limit > time else { return }
        player.currentTime = time
        playhead = time
        if player.play() {
            previewEnd = limit
        } else {
            errorMessage = "无法播放录音。"
        }
    }

    private func updatePlayhead() {
        guard let player, let previewEnd else { return }
        if !player.isPlaying || player.currentTime >= previewEnd {
            playhead = previewEnd
            stopPreview()
        } else {
            playhead = player.currentTime
        }
    }

    private func stopPreview() {
        guard previewEnd != nil else { return }
        player?.stop()
        previewEnd = nil
    }

    private func save() {
        guard !isSaving, applyDrafts() else { return }
        stopPreview()
        isSaving = true
        errorMessage = nil
        let source = recording.url
        let range = start..<end
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try RecordingTrim.save(source: source, destination: destination, range: range)
                }.value
                didSave()
                dismiss()
            } catch {
                errorMessage = "无法保存裁剪副本。\(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}

private enum RecordingTrim {
    static func save(source: URL, destination: URL, range: Range<TimeInterval>) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try writeSlice(source: source, destination: temporary, range: range)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func writeSlice(source: URL, destination: URL, range: Range<TimeInterval>) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let lower = AVAudioFramePosition((range.lowerBound * format.sampleRate).rounded())
        let upper = min(input.length, AVAudioFramePosition((range.upperBound * format.sampleRate).rounded()))
        guard lower >= 0, lower < upper,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            throw RecordingError("选中的时间范围没有音频。")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount
        ]
        let output = try AVAudioFile(forWriting: destination, settings: settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        input.framePosition = lower
        while input.framePosition < upper {
            let frames = AVAudioFrameCount(min(Int64(buffer.frameCapacity), upper - input.framePosition))
            try input.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0 else { throw RecordingError("录音在选中的时间范围内提前结束。") }
            try output.write(from: buffer)
        }
        if #available(macOS 15.0, *) { output.close() }
    }
}
