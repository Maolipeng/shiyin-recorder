import AVFoundation
import CoreMedia
import Speech

enum TranscriptLanguage: String, CaseIterable, Sendable {
    case mandarin = "zh-CN"
    case english = "en-US"
    case japanese = "ja-JP"

    var label: String {
        switch self {
        case .mandarin: "普通话"
        case .english: "英语"
        case .japanese: "日语"
        }
    }
}

struct LiveTranscriptUpdate: Sendable {
    let text: String
    let isFinal: Bool
    let start: Double?
    let end: Double?
}

@available(macOS 26.0, *)
enum NativeTranscription {
    enum Input: Sendable {
        case file(URL)
        case live(LiveAudioFeed)
    }

    static func run(input: Input, language: TranscriptLanguage, ready: @escaping @Sendable () async -> Void,
                    update: @escaping @Sendable (LiveTranscriptUpdate) async -> Void) async throws -> TranscriptDocument {
        let locale = Locale(identifier: language.rawValue)
        let cues: [TranscriptCue]
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let transcriber = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
            cues = try await analyze(transcriber, results: transcriber.results, input: input, ready: ready, update: update) {
                String($0.text.characters)
            }
        } else if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let preset: DictationTranscriber.Preset
            switch input {
            case .file: preset = .timeIndexedLongDictation
            case .live: preset = .progressiveLongDictation
            }
            let transcriber = DictationTranscriber(locale: supported, preset: preset)
            cues = try await analyze(transcriber, results: transcriber.results, input: input, ready: ready, update: update) {
                String($0.text.characters)
            }
        } else {
            throw RecordingError("这台 Mac 的本地转写暂不支持\(language.label)。")
        }
        return TranscriptDocument(language: language.rawValue, cues: cues.sorted { $0.start < $1.start })
    }

    private static func analyze<Results: AsyncSequence & Sendable>(
        _ module: any SpeechModule, results: Results, input: Input, ready: @escaping @Sendable () async -> Void,
        update: @escaping @Sendable (LiveTranscriptUpdate) async -> Void, text: @escaping @Sendable (Results.Element) -> String
    ) async throws -> [TranscriptCue] where Results.Element: SpeechModuleResult & Sendable {
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await download.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [module])
        let liveFormat: AVAudioFormat?
        if case .live = input {
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
                  format.sampleRate > 0,
                  format.commonFormat == .pcmFormatInt16 || format.commonFormat == .pcmFormatFloat32 else {
                throw RecordingError("无法准备实时转写音频格式。")
            }
            liveFormat = format
            try await analyzer.prepareToAnalyze(in: format)
        } else {
            liveFormat = nil
        }
        await ready()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: [TranscriptCue]?.self) { group in
                group.addTask {
                    let last: CMTime?
                    switch input {
                    case let .file(url): last = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url))
                    case let .live(feed):
                        guard let liveFormat else { throw RecordingError("无法启动实时转写。") }
                        last = try await analyzer.analyzeSequence(LiveSpeechSequence(feed: feed, format: liveFormat))
                    }
                    if let last { try await analyzer.finalizeAndFinish(through: last) }
                    else { await analyzer.cancelAndFinishNow() }
                    return nil
                }
                group.addTask {
                    var cues: [TranscriptCue] = []
                    for try await result in results {
                        let value = text(result).trimmingCharacters(in: .whitespacesAndNewlines)
                        let rawStart = result.range.start.seconds
                        let rawEnd = result.range.end.seconds
                        let validRange = rawStart.isFinite && rawEnd.isFinite
                        let start = validRange ? max(0, rawStart) : nil
                        let end = validRange ? max((start ?? 0) + 0.001, rawEnd) : nil
                        await update(LiveTranscriptUpdate(text: value, isFinal: result.isFinal, start: start, end: end))
                        if result.isFinal, !value.isEmpty, let start, let end {
                            cues.append(TranscriptCue(start: start, end: end, text: value))
                        }
                    }
                    return cues
                }
                do {
                    var transcript: [TranscriptCue] = []
                    for try await result in group { if let result { transcript = result } }
                    return transcript
                } catch {
                    group.cancelAll()
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

@available(macOS 26.0, *)
private struct LiveSpeechSequence: AsyncSequence, Sendable {
    typealias Element = AnalyzerInput
    let feed: LiveAudioFeed
    let format: AVAudioFormat

    func makeAsyncIterator() -> Iterator { Iterator(feed: feed, format: format) }

    struct Iterator: AsyncIteratorProtocol {
        let feed: LiveAudioFeed
        let format: AVAudioFormat
        var chunks: [LiveAudioChunk] = []
        var cursor: Double?

        mutating func next() async throws -> AnalyzerInput? {
            let frames = Int(format.sampleRate * 0.16)
            let span = Double(frames) / format.sampleRate
            while !Task.isCancelled {
                let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
                chunks += feed.drain()
                if let earliest = chunks.map(\.start).min(), cursor == nil { cursor = earliest }
                if let current = cursor, current < now - 2.5 { cursor = now - 2.5 }
                if let start = cursor, start + span <= now - 0.30 {
                    chunks.removeAll { $0.end <= start }
                    let buffer = try render(start: start, frames: frames)
                    cursor = start + span
                    return AnalyzerInput(buffer: buffer)
                }
                try await Task.sleep(for: .milliseconds(75))
            }
            return nil
        }

        private func render(start: Double, frames: Int) throws -> AVAudioPCMBuffer {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
                throw RecordingError("无法创建实时转写缓冲区。")
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            var mixed = [Float](repeating: 0, count: frames)
            let rate = format.sampleRate
            for chunk in chunks {
                let first = Swift.min(frames, Swift.max(0, Int(ceil((chunk.start - start) * rate))))
                let last = Swift.min(frames, Swift.max(0, Int(ceil((chunk.end - start) * rate))))
                guard first < last else { continue }
                for index in first..<last {
                    let source = Swift.max(0, (start + Double(index) / rate - chunk.start) * chunk.sampleRate)
                    let lower = Swift.min(Int(source), chunk.samples.count - 1)
                    let upper = Swift.min(lower + 1, chunk.samples.count - 1)
                    let weight = Float(source - Double(lower))
                    mixed[index] += (chunk.samples[lower] + (chunk.samples[upper] - chunk.samples[lower]) * weight) * feed.gain
                }
            }
            let channels = Int(format.channelCount)
            for channel in 0..<channels {
                let plane = format.isInterleaved ? 0 : channel
                let offset = format.isInterleaved ? channel : 0
                if let destination = buffer.floatChannelData?[plane] {
                    for index in 0..<frames { destination[index * buffer.stride + offset] = mixed[index] }
                } else if let destination = buffer.int16ChannelData?[plane] {
                    for index in 0..<frames {
                        let sample = Swift.max(-1, Swift.min(1, mixed[index]))
                        destination[index * buffer.stride + offset] = Int16(sample * Float(Int16.max))
                    }
                }
            }
            return buffer
        }
    }
}
