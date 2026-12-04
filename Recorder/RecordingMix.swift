import AVFoundation
import Foundation

struct MixOutput: Sendable {
    let stagedStems: StagedStems?
    let speakerProfile: SpeakerActivityProfile?
}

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

    static func mixSamples(_ system: Float, _ microphone: Float, systemGain: Float, microphoneGain: Float) -> Float {
        softLimit(system * systemGain + microphone * microphoneGain)
    }

    /// Computes gentle auto-balance multipliers so two tracks with mismatched loudness converge
    /// toward their geometric mean without over-amplifying quiet noise floors.
    static func computeAutoBalanceMultipliers(
        systemActiveRMS: Float?,
        microphoneActiveRMS: Float?
    ) -> (system: Float, microphone: Float) {
        let minActive: Float = 0.005
        guard let sys = systemActiveRMS, let mic = microphoneActiveRMS,
              sys >= minActive, mic >= minActive else {
            return (1.0, 1.0)
        }
        let target = sqrt(sys * mic)
        let clampRange: ClosedRange<Float> = 0.55...2.2
        let sysScale = min(clampRange.upperBound, max(clampRange.lowerBound, target / sys))
        let micScale = min(clampRange.upperBound, max(clampRange.lowerBound, target / mic))
        return (sysScale, micScale)
    }

    @discardableResult
    static func save(
        system: CapturedTrack,
        microphone: CapturedTrack,
        destination: URL,
        configuration: MixConfiguration = .standard
    ) async throws -> MixOutput {
        try await Task.detached(priority: .userInitiated) {
            try mixToM4A(system: system, microphone: microphone, destination: destination, configuration: configuration)
        }.value
    }

    private static func mixToM4A(
        system: CapturedTrack,
        microphone: CapturedTrack,
        destination: URL,
        configuration: MixConfiguration
    ) throws -> MixOutput {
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

        let autoGains: (system: Float, microphone: Float)
        if configuration.autoBalanceLoudness {
            let sysRMS = measureActiveRMS(url: system.url)
            let micRMS = measureActiveRMS(url: microphone.url)
            autoGains = computeAutoBalanceMultipliers(systemActiveRMS: sysRMS, microphoneActiveRMS: micRMS)
        } else {
            autoGains = (1.0, 1.0)
        }

        let effectiveSystemGain = autoGains.system * configuration.systemGain
        let effectiveMicGain = autoGains.microphone * configuration.microphoneGain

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

        var stagedStems: StagedStems?
        var systemStemFile: AVAudioFile?
        var micStemFile: AVAudioFile?
        var systemStemBuffer: AVAudioPCMBuffer?
        var micStemBuffer: AVAudioPCMBuffer?

        let chunkSize = 8192
        if configuration.saveSeparateStems {
            AppStorage.migrateLegacyDirectoriesIfNeeded()
            let stemsRoot = AppStorage.appSupportFolder.appendingPathComponent("Stems", isDirectory: true)
            let stagingDir = stemsRoot.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let sysStemURL = stagingDir.appendingPathComponent(StemStore.systemFileName)
            let micStemURL = stagingDir.appendingPathComponent(StemStore.microphoneFileName)
            do {
                systemStemFile = try AVAudioFile(
                    forWriting: sysStemURL,
                    settings: settings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
                micStemFile = try AVAudioFile(
                    forWriting: micStemURL,
                    settings: settings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
                systemStemBuffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AVAudioFrameCount(chunkSize))
                micStemBuffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AVAudioFrameCount(chunkSize))
                stagedStems = StagedStems(directory: stagingDir, systemURL: sysStemURL, microphoneURL: micStemURL)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                throw error
            }
        }

        guard let mixBuffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AVAudioFrameCount(chunkSize)),
              let leftOut = mixBuffer.floatChannelData?[0],
              let rightOut = mixBuffer.floatChannelData?[1] else {
            stagedStems?.cleanup()
            throw RecordingError("无法分配混音缓冲区。")
        }

        let collectProfile = configuration.collectSpeakerProfile
        let binFrames = max(1, Int((outputSampleRate * SpeakerActivityProfile.defaultBinDuration).rounded()))
        var sysBins: [Float] = []
        var micBins: [Float] = []
        var sysBinEnergy: Double = 0
        var micBinEnergy: Double = 0
        var binSamples = 0

        do {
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

                let stemSysL = systemStemBuffer?.floatChannelData?[0]
                let stemSysR = systemStemBuffer?.floatChannelData?[1]
                let stemMicL = micStemBuffer?.floatChannelData?[0]
                let stemMicR = micStemBuffer?.floatChannelData?[1]

                for i in 0..<produced {
                    let sL = i < sysFrames ? sysL[i] : 0
                    let sR = i < sysFrames ? sysR[i] : 0
                    let mL = i < micFrames ? micL[i] : 0
                    let mR = i < micFrames ? micR[i] : 0

                    leftOut[i] = mixSamples(sL, mL, systemGain: effectiveSystemGain, microphoneGain: effectiveMicGain)
                    rightOut[i] = mixSamples(sR, mR, systemGain: effectiveSystemGain, microphoneGain: effectiveMicGain)

                    if let stemSysL, let stemSysR, let stemMicL, let stemMicR {
                        stemSysL[i] = sL
                        stemSysR[i] = sR
                        stemMicL[i] = mL
                        stemMicR[i] = mR
                    }

                    if collectProfile {
                        sysBinEnergy += 0.5 * Double(sL * sL + sR * sR)
                        micBinEnergy += 0.5 * Double(mL * mL + mR * mR)
                        binSamples += 1
                        if binSamples >= binFrames {
                            sysBins.append(Float(sqrt(sysBinEnergy / Double(binSamples))))
                            micBins.append(Float(sqrt(micBinEnergy / Double(binSamples))))
                            sysBinEnergy = 0
                            micBinEnergy = 0
                            binSamples = 0
                        }
                    }
                }

                mixBuffer.frameLength = AVAudioFrameCount(produced)
                try output.write(from: mixBuffer)

                if let systemStemFile, let micStemFile, let systemStemBuffer, let micStemBuffer {
                    systemStemBuffer.frameLength = AVAudioFrameCount(produced)
                    micStemBuffer.frameLength = AVAudioFrameCount(produced)
                    try systemStemFile.write(from: systemStemBuffer)
                    try micStemFile.write(from: micStemBuffer)
                }

                cursor += Int64(produced)
            }

            if collectProfile, binSamples > 0 {
                sysBins.append(Float(sqrt(sysBinEnergy / Double(binSamples))))
                micBins.append(Float(sqrt(micBinEnergy / Double(binSamples))))
            }

            if #available(macOS 15.0, *) {
                output.close()
                systemStemFile?.close()
                micStemFile?.close()
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            stagedStems?.cleanup()
            throw error
        }

        let profile = collectProfile
            ? SpeakerActivityProfile(
                binDuration: SpeakerActivityProfile.defaultBinDuration,
                systemRMS: sysBins,
                microphoneRMS: micBins
            )
            : nil
        return MixOutput(stagedStems: stagedStems, speakerProfile: profile)
    }

    private static func measureActiveRMS(url: URL) -> Float? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard channels > 0 else { return nil }
        let blockFrames = max(512, Int((format.sampleRate * 0.1).rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(blockFrames)) else {
            return nil
        }

        let noiseGate: Float = 0.005
        var activeEnergySum: Double = 0
        var activeBlockCount = 0

        while file.framePosition < file.length {
            let remaining = file.length - file.framePosition
            let toRead = AVAudioFrameCount(min(Int64(blockFrames), remaining))
            do {
                try file.read(into: buffer, frameCount: toRead)
            } catch {
                break
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channelData = buffer.floatChannelData else { break }

            var blockEnergy: Double = 0
            for ch in 0..<channels {
                let ptr = channelData[ch]
                for i in 0..<frames {
                    let s = ptr[i]
                    if s.isFinite { blockEnergy += Double(s * s) }
                }
            }
            let rms = Float(sqrt(blockEnergy / Double(frames * channels)))
            if rms >= noiseGate {
                activeEnergySum += Double(rms * rms)
                activeBlockCount += 1
            }
        }

        guard activeBlockCount > 0 else { return nil }
        return Float(sqrt(activeEnergySum / Double(activeBlockCount)))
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
