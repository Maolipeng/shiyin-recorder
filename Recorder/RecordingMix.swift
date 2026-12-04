import AVFoundation
import Foundation

enum RecordingMix {
    static let outputSampleRate: Double = 48_000
    static let limiterThreshold: Float = 0.80
    static let limiterHeadroom: Float = 0.19

    /// Transparent unity gain below `limiterThreshold`, smooth tanh soft-knee limiting above it.
    /// Keeps single-source speech/audio at full loudness while preventing hard clipping on dual-track peaks.
    static func softLimit(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let magnitude = abs(sample)
        if magnitude <= limiterThreshold { return sample }
        let compressed = limiterThreshold + limiterHeadroom * tanhf((magnitude - limiterThreshold) / limiterHeadroom)
        return sample >= 0 ? compressed : -compressed
    }

    static func mixSamples(_ system: Float, _ microphone: Float) -> Float {
        softLimit(system + microphone)
    }

    static func save(system: CapturedTrack, microphone: CapturedTrack, destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try mixToM4A(system: system, microphone: microphone, destination: destination)
        }.value
    }

    private static func mixToM4A(system: CapturedTrack, microphone: CapturedTrack, destination: URL) throws {
        guard let mixFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: outputSampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw RecordingError("无法初始化混音音频格式。")
        }

        let systemTime = system.metrics.firstHostTime ?? 0
        let micTime = microphone.metrics.firstHostTime ?? 0
        let commonStart = systemTime > 0 && micTime > 0 ? min(systemTime, micTime) : 0

        let systemOffset = frameOffset(hostTime: system.metrics.firstHostTime, commonStart: commonStart)
        let micOffset = frameOffset(hostTime: microphone.metrics.firstHostTime, commonStart: commonStart)

        let systemReader = try TrackPCMReader(url: system.url, targetFormat: mixFormat, startOffset: systemOffset)
        let micReader = try TrackPCMReader(url: microphone.url, targetFormat: mixFormat, startOffset: micOffset)

        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mix.m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: outputSampleRate,
            AVNumberOfChannelsKey: 2
        ]
        let output = try AVAudioFile(
            forWriting: temporary,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let chunkSize = 8192
        guard let mixBuffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AVAudioFrameCount(chunkSize)),
              let leftOut = mixBuffer.floatChannelData?[0],
              let rightOut = mixBuffer.floatChannelData?[1] else {
            throw RecordingError("无法分配混音缓冲区。")
        }

        var cursor: Int64 = 0
        while !systemReader.isFinished || !micReader.isFinished {
            let sysFrames = try systemReader.read(at: cursor, maxFrames: chunkSize)
            let micFrames = try micReader.read(at: cursor, maxFrames: chunkSize)
            let produced = max(sysFrames, micFrames)
            guard produced > 0 else { break }

            let sysL = systemReader.leftChannel
            let sysR = systemReader.rightChannel
            let micL = micReader.leftChannel
            let micR = micReader.rightChannel

            for i in 0..<produced {
                let sL = i < sysFrames ? sysL[i] : 0
                let sR = i < sysFrames ? sysR[i] : 0
                let mL = i < micFrames ? micL[i] : 0
                let mR = i < micFrames ? micR[i] : 0
                leftOut[i] = mixSamples(sL, mL)
                rightOut[i] = mixSamples(sR, mR)
            }
            mixBuffer.frameLength = AVAudioFrameCount(produced)
            try output.write(from: mixBuffer)
            cursor += Int64(produced)
        }

        if #available(macOS 15.0, *) { output.close() }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func frameOffset(hostTime: UInt64?, commonStart: UInt64) -> Int64 {
        guard commonStart > 0, let hostTime, hostTime > commonStart else { return 0 }
        let seconds = AVAudioTime.seconds(forHostTime: hostTime - commonStart)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64((seconds * outputSampleRate).rounded())
    }
}

private final class TrackPCMReader {
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let inputBuffer: AVAudioPCMBuffer
    private let outputBuffer: AVAudioPCMBuffer
    private let startOffset: Int64
    private(set) var isFinished = false
    private var reachedEOF = false

    var leftChannel: UnsafeMutablePointer<Float> { outputBuffer.floatChannelData![0] }
    var rightChannel: UnsafeMutablePointer<Float> { outputBuffer.floatChannelData![1] }

    init(url: URL, targetFormat: AVAudioFormat, startOffset: Int64) throws {
        self.file = try AVAudioFile(forReading: url)
        self.startOffset = startOffset
        guard let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat),
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 8192) else {
            throw RecordingError("无法读取混音所需的音轨。")
        }
        self.converter = converter
        self.inputBuffer = inputBuffer
        self.outputBuffer = outputBuffer
    }

    /// Fills `outputBuffer` with up to `maxFrames` aligned to timeline `cursor`. Returns frames written.
    func read(at cursor: Int64, maxFrames: Int) throws -> Int {
        guard !isFinished else { return 0 }
        let count = min(maxFrames, Int(outputBuffer.frameCapacity))

        // If cursor is still before this track's start offset, emit leading silence.
        if cursor < startOffset {
            let silenceFrames = Int(min(Int64(count), startOffset - cursor))
            memset(leftChannel, 0, silenceFrames * MemoryLayout<Float>.stride)
            memset(rightChannel, 0, silenceFrames * MemoryLayout<Float>.stride)
            outputBuffer.frameLength = AVAudioFrameCount(silenceFrames)
            return silenceFrames
        }

        outputBuffer.frameLength = 0
        var readError: Error?
        var convertError: NSError?

        let status = converter.convert(to: outputBuffer, error: &convertError) { requested, outStatus in
            if self.reachedEOF {
                outStatus.pointee = .endOfStream
                return nil
            }
            let remaining = self.file.length - self.file.framePosition
            if remaining <= 0 {
                self.reachedEOF = true
                outStatus.pointee = .endOfStream
                return nil
            }
            let toRead = AVAudioFrameCount(min(Int64(self.inputBuffer.frameCapacity), min(Int64(requested), remaining)))
            do {
                try self.file.read(into: self.inputBuffer, frameCount: toRead)
                if self.inputBuffer.frameLength == 0 {
                    self.reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return self.inputBuffer
            } catch {
                readError = error
                outStatus.pointee = .endOfStream
                return nil
            }
        }

        if let readError { throw readError }
        if let convertError { throw convertError }

        let frames = Int(outputBuffer.frameLength)
        if status == .endOfStream || frames == 0 {
            isFinished = true
        }
        return frames
    }
}
