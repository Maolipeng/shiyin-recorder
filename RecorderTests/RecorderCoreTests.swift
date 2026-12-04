import AVFoundation
import CoreAudio
import XCTest
@testable import Recorder

final class RecorderCoreTests: XCTestCase {

    // MARK: - Filename Parsing & Validation

    @MainActor
    func testParseRecordingTitleStandardAndMultiSeparator() {
        XCTAssertEqual(
            RecorderModel.parseRecordingTitle(from: "2026-12-04 102000 · 产品周会 · A1B2C3D4"),
            "产品周会"
        )
        XCTAssertEqual(
            RecorderModel.parseRecordingTitle(from: "2026-12-04 102000 · Google Chrome · 演讲实录 · 9F8E7D6C"),
            "Google Chrome · 演讲实录"
        )
        XCTAssertEqual(
            RecorderModel.parseRecordingTitle(from: "手动命名的音频"),
            "手动命名的音频"
        )
    }

    @MainActor
    func testValidatedNameRules() throws {
        XCTAssertEqual(try RecorderModel.validatedName("  会议纪要 01  "), "会议纪要 01")
        XCTAssertThrowsError(try RecorderModel.validatedName(""))
        XCTAssertThrowsError(try RecorderModel.validatedName("   "))
        XCTAssertThrowsError(try RecorderModel.validatedName(".hidden"))
        XCTAssertThrowsError(try RecorderModel.validatedName("a/b"))
        XCTAssertThrowsError(try RecorderModel.validatedName("a:b"))
        XCTAssertThrowsError(try RecorderModel.validatedName("line1\nline2"))
        XCTAssertThrowsError(try RecorderModel.validatedName(String(repeating: "测", count: 60)))
    }

    // MARK: - Trim Time Formatting & Parsing

    func testTrimTimeFormatAndParse() {
        XCTAssertEqual(trimTime(0), "00:00.00")
        XCTAssertEqual(trimTime(84.5), "01:24.50")
        XCTAssertEqual(trimTime(3661.25), "1:01:01.25")
        XCTAssertEqual(trimTime(84.5, precision: false), "01:24")

        XCTAssertEqual(parseTrimTime("84.5") ?? -1, 84.5, accuracy: 0.001)
        XCTAssertEqual(parseTrimTime("01:24.50") ?? -1, 84.5, accuracy: 0.001)
        XCTAssertEqual(parseTrimTime("1:01:01.25") ?? -1, 3661.25, accuracy: 0.001)
        XCTAssertNil(parseTrimTime(""))
        XCTAssertNil(parseTrimTime("-5"))
        XCTAssertNil(parseTrimTime("01:75"))
        XCTAssertNil(parseTrimTime("abc"))
    }

    // MARK: - Transcript Document & Store

    func testTranscriptSRTFormattingAndOverlapClamping() {
        let cues = [
            TranscriptCue(start: 0.0, end: 5.5, text: "第一句"),
            TranscriptCue(start: 4.2, end: 8.0, text: "第二句重叠"),
            TranscriptCue(start: 3661.456, end: 3665.0, text: "超过一小时")
        ]
        let doc = TranscriptDocument(language: "zh-CN", cues: cues)
        XCTAssertEqual(doc.plainText, "第一句\n第二句重叠\n超过一小时")

        let srt = doc.subtitles
        XCTAssertTrue(srt.contains("1\n00:00:00,000 --> 00:00:04,200\n第一句"))
        XCTAssertTrue(srt.contains("2\n00:00:04,200 --> 00:00:08,000\n第二句重叠"))
        XCTAssertTrue(srt.contains("3\n01:01:01,456 --> 01:01:05,000\n超过一小时"))
    }

    func testTranscriptStoreLifecycleAndRemove() throws {
        let testKey = "unit-test-\(UUID().uuidString)"
        defer { TranscriptStore.remove(testKey) }

        XCTAssertFalse(TranscriptStore.exists(testKey))
        let doc = TranscriptDocument(language: "zh-CN", cues: [TranscriptCue(start: 0, end: 1.5, text: "测试")])
        try TranscriptStore.save(doc, for: testKey)
        XCTAssertTrue(TranscriptStore.exists(testKey))

        let loaded = TranscriptStore.load(testKey)
        XCTAssertEqual(loaded?.language, "zh-CN")
        XCTAssertEqual(loaded?.cues.count, 1)
        XCTAssertEqual(loaded?.cues.first?.text, "测试")

        TranscriptStore.remove(testKey)
        XCTAssertFalse(TranscriptStore.exists(testKey))
        XCTAssertNil(TranscriptStore.load(testKey))
    }

    // MARK: - LiveAudioTrack Ring Buffer (Mono / Stereo / Multi-Channel / Overflow)

    func testLiveAudioTrackDownmixAndOverflow() throws {
        let track = LiveAudioTrack()

        // 4-channel non-interleaved buffer (simulating a 4-channel audio interface with signal on Ch1)
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)!
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512) else {
            XCTFail("Failed to allocate 4-channel PCM buffer")
            return
        }
        buffer.frameLength = 512
        for ch in 0..<4 {
            let ptr = buffer.floatChannelData![ch]
            for i in 0..<512 {
                ptr[i] = ch == 0 ? 0.6 : 0.0
            }
        }

        track.append(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
                     frames: 512,
                     format: format.streamDescription.pointee,
                     hostTime: mach_absolute_time())

        let chunks = track.drain()
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].samples.count, 512)
        XCTAssertEqual(chunks[0].samples[0], 0.6, accuracy: 0.001)
        XCTAssertTrue(track.drain().isEmpty)

        // Overflow test (> 256 slots) should keep ring bounded without crashing
        for _ in 0..<300 {
            track.append(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList),
                         frames: 512,
                         format: format.streamDescription.pointee,
                         hostTime: mach_absolute_time())
        }
        let drained = track.drain()
        XCTAssertEqual(drained.count, 256)
    }

    // MARK: - Soft-Knee Limiter & End-to-End Mixing

    func testSoftLimiterLinearitySymmetryAndCeiling() {
        // Linear unity region below threshold (0.80)
        XCTAssertEqual(RecordingMix.softLimit(0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(RecordingMix.softLimit(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(RecordingMix.softLimit(-0.79), -0.79, accuracy: 0.0001)

        // Dual peak mixing stays strictly below 1.0 (zero clipping)
        let dualPeak = RecordingMix.mixSamples(1.0, 1.0)
        XCTAssertGreaterThan(dualPeak, 0.85)
        XCTAssertLessThan(dualPeak, 1.0)

        // Symmetry & extreme values & NaN guard
        XCTAssertEqual(RecordingMix.softLimit(-1.5), -RecordingMix.softLimit(1.5), accuracy: 0.0001)
        XCTAssertLessThan(RecordingMix.softLimit(100.0), 1.0)
        XCTAssertEqual(RecordingMix.softLimit(.nan), 0.0)
    }

    func testRecordingMixEndToEndProducesValidM4A() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("recorder-mix-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sysURL = dir.appendingPathComponent("sys.m4a")
        let micURL = dir.appendingPathComponent("mic.m4a")
        let outURL = dir.appendingPathComponent("mixed.m4a")

        try writeTestTone(to: sysURL, frequency: 440, channels: 2, frames: 24_000)
        try writeTestTone(to: micURL, frequency: 660, channels: 1, frames: 24_000)

        let sysTrack = CapturedTrack(url: sysURL, metrics: CaptureMetrics(peak: 0.5, receivedSignal: true, wroteAudio: true, firstHostTime: 1000, writeError: noErr), status: noErr)
        let micTrack = CapturedTrack(url: micURL, metrics: CaptureMetrics(peak: 0.5, receivedSignal: true, wroteAudio: true, firstHostTime: 1000, writeError: noErr), status: noErr)

        try await RecordingMix.save(system: sysTrack, microphone: micTrack, destination: outURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        let resultFile = try AVAudioFile(forReading: outURL)
        XCTAssertEqual(resultFile.processingFormat.channelCount, 2)
        XCTAssertGreaterThan(resultFile.length, 20_000)
    }

    private func writeTestTone(to url: URL, frequency: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw RecordingError("Test buffer failed")
        }
        buffer.frameLength = frames
        for ch in 0..<Int(channels) {
            let data = buffer.floatChannelData![ch]
            for i in 0..<Int(frames) {
                data[i] = Float(sin(2.0 * .pi * frequency * Double(i) / 48_000.0)) * 0.4
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    // MARK: - Mini Mode & Timing Helpers

    @MainActor
    func testMiniModeAndPinDefaults() {
        let model = RecorderModel()
        XCTAssertFalse(model.isMiniMode)
        XCTAssertTrue(model.isMiniAlwaysOnTop)
        XCTAssertFalse(model.showMiniTranscript)
        XCTAssertFalse(model.canTogglePause)
        XCTAssertFalse(model.isCapturing)

        model.toggleMiniMode()
        XCTAssertTrue(model.isMiniMode)
        model.toggleMiniPin()
        XCTAssertFalse(model.isMiniAlwaysOnTop)
        model.toggleMiniTranscript()
        XCTAssertTrue(model.showMiniTranscript)

        model.toggleMiniMode()
        XCTAssertFalse(model.isMiniMode)
    }

    @MainActor
    func testStopwatchSecondsComputation() {
        let clock = ContinuousClock()
        let start = clock.now
        let later = start.advanced(by: .milliseconds(1250))
        XCTAssertEqual(RecorderModel.seconds(from: start, to: later), 1.25, accuracy: 0.001)
        XCTAssertEqual(RecorderModel.seconds(from: later, to: start), 0.0, accuracy: 0.0001)
    }

    // MARK: - Legacy Storage Migration

    func testMigrateDirectoryPreservesTranscriptKeyAndMergesSafely() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shiyin-migration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Case 1: Direct move when target does not exist (inode / TranscriptStore key preserved)
        let legacyA = root.appendingPathComponent("内录A", isDirectory: true)
        let targetA = root.appendingPathComponent("拾音A", isDirectory: true)
        try fm.createDirectory(at: legacyA, withIntermediateDirectories: true)
        let sampleA = legacyA.appendingPathComponent("meeting.m4a")
        try Data("audio-a".utf8).write(to: sampleA)
        let keyBeforeMove = try TranscriptStore.key(for: sampleA)

        AppStorage.migrateDirectory(from: legacyA, to: targetA)

        XCTAssertFalse(fm.fileExists(atPath: legacyA.path))
        let movedA = targetA.appendingPathComponent("meeting.m4a")
        XCTAssertTrue(fm.fileExists(atPath: movedA.path))
        XCTAssertEqual(try TranscriptStore.key(for: movedA), keyBeforeMove)

        // Case 2: Merge when both legacy and target exist (preserves existing target files & merges nested categories)
        let legacyB = root.appendingPathComponent("内录B", isDirectory: true)
        let targetB = root.appendingPathComponent("拾音B", isDirectory: true)
        try fm.createDirectory(at: legacyB.appendingPathComponent("会议", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: targetB.appendingPathComponent("会议", isDirectory: true), withIntermediateDirectories: true)
        try Data("old-only".utf8).write(to: legacyB.appendingPathComponent("old.m4a"))
        try Data("nested-old".utf8).write(to: legacyB.appendingPathComponent("会议/note.m4a"))
        try Data("legacy-version".utf8).write(to: legacyB.appendingPathComponent("same.m4a"))
        try Data("target-version".utf8).write(to: targetB.appendingPathComponent("same.m4a"))

        AppStorage.migrateDirectory(from: legacyB, to: targetB)

        XCTAssertTrue(fm.fileExists(atPath: targetB.appendingPathComponent("old.m4a").path))
        XCTAssertTrue(fm.fileExists(atPath: targetB.appendingPathComponent("会议/note.m4a").path))
        XCTAssertEqual(try String(contentsOf: targetB.appendingPathComponent("same.m4a"), encoding: .utf8), "target-version")
    }
}
