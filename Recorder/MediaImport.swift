import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum MediaImport {
    static let supportedExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aiff", "aif", "caf", "flac", "aac", "m4b",
        "mp4", "mov", "m4v"
    ]

    static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [
            .audio, .mpeg4Audio, .mp3, .wav, .aiff,
            .movie, .mpeg4Movie, .quickTimeMovie
        ]
        for ext in ["flac", "caf", "aac", "m4b", "m4v"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    static func isSupported(url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Imports an audio or video file as a standard `.m4a` file at `destination`.
    /// `.m4a` files are copied directly without re-encoding; other audio/video formats have their audio extracted/transcoded.
    static func importFile(from source: URL, to destination: URL) async throws {
        guard isSupported(url: source) else {
            throw RecordingError("暂不支持导入「\(source.lastPathComponent)」格式。")
        }

        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let tempDir = parent.appendingPathComponent(".shiyin-import-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let temporary = tempDir.appendingPathComponent("\(UUID().uuidString).m4a")
        defer {
            try? FileManager.default.removeItem(at: temporary)
            if let remaining = try? FileManager.default.contentsOfDirectory(atPath: tempDir.path), remaining.isEmpty {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        // Fast lossless copy for valid M4A files
        if source.pathExtension.lowercased() == "m4a",
           let audioFile = try? AVAudioFile(forReading: source),
           audioFile.length > 0 {
            try FileManager.default.copyItem(at: source, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: destination)
            return
        }

        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw RecordingError("「\(source.lastPathComponent)」不包含可提取的音轨。")
        }

        // Primary path: AVAssetExportSession (handles MP4/MOV/M4V/MP3/AAC/WAV/FLAC natively)
        do {
            try await exportWithAssetSession(asset: asset, to: temporary)
            guard FileManager.default.fileExists(atPath: temporary.path) else {
                throw RecordingError("导出未生成音频文件。")
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
            return
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            // Fallback path for audio files (e.g., multi-channel WAV/AIFF/CAF) via AVAudioFile + AVAudioConverter
            try transcodeAudioFile(from: source, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    private static func exportWithAssetSession(asset: AVAsset, to outputURL: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw RecordingError("无法创建音频提取任务。")
        }
        if #available(macOS 15.0, *) {
            try await session.export(to: outputURL, as: .m4a)
        } else {
            session.outputURL = outputURL
            session.outputFileType = .m4a
            await session.export()
            guard session.status == .completed else {
                throw session.error ?? RecordingError("提取音轨失败。")
            }
        }
    }

    private static func transcodeAudioFile(from source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        guard input.length > 0 else {
            throw RecordingError("「\(source.lastPathComponent)」没有可导入的音频内容。")
        }
        let targetChannels: AVAudioChannelCount = min(2, max(1, input.processingFormat.channelCount))
        let targetRate: Double = 48_000
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: targetChannels,
            interleaved: false
        ),
        let converter = AVAudioConverter(from: input.processingFormat, to: targetFormat),
        let inBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
        let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 8192) else {
            throw RecordingError("无法转换「\(source.lastPathComponent)」的音频格式。")
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: targetRate,
            AVNumberOfChannelsKey: targetChannels
        ]
        let output = try AVAudioFile(
            forWriting: destination,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        var reachedEOF = false
        while true {
            outBuffer.frameLength = 0
            var readError: Error?
            var convertError: NSError?
            let status = converter.convert(to: outBuffer, error: &convertError) { requested, outStatus in
                if reachedEOF {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let remaining = input.length - input.framePosition
                if remaining <= 0 {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let toRead = AVAudioFrameCount(min(Int64(inBuffer.frameCapacity), min(Int64(requested), remaining)))
                do {
                    try input.read(into: inBuffer, frameCount: toRead)
                    if inBuffer.frameLength == 0 {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuffer
                } catch {
                    readError = error
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let readError { throw readError }
            if let convertError { throw convertError }
            if outBuffer.frameLength > 0 {
                try output.write(from: outBuffer)
            }
            if status == .endOfStream || outBuffer.frameLength == 0 {
                break
            }
        }
        if #available(macOS 15.0, *) { output.close() }
    }
}
