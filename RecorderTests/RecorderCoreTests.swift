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

    // MARK: - Playback Rate, Bookmarks & Full-Text Transcript Search

    @MainActor
    func testPlaybackRateFormattingAndCycling() {
        XCTAssertEqual(RecorderModel.formatPlaybackRate(0.75), "0.75x")
        XCTAssertEqual(RecorderModel.formatPlaybackRate(1.0), "1x")
        XCTAssertEqual(RecorderModel.formatPlaybackRate(1.25), "1.25x")
        XCTAssertEqual(RecorderModel.formatPlaybackRate(1.5), "1.5x")
        XCTAssertEqual(RecorderModel.formatPlaybackRate(2.0), "2x")

        let model = RecorderModel()
        XCTAssertEqual(model.playbackRate, 1.0)
        model.cyclePlaybackRate()
        XCTAssertEqual(model.playbackRate, 1.25)
        model.cyclePlaybackRate()
        XCTAssertEqual(model.playbackRate, 1.5)
        model.cyclePlaybackRate()
        XCTAssertEqual(model.playbackRate, 2.0)
        model.cyclePlaybackRate()
        XCTAssertEqual(model.playbackRate, 0.75)
        model.cyclePlaybackRate()
        XCTAssertEqual(model.playbackRate, 1.0)
    }

    func testBookmarkStoreSortingAndCleanup() throws {
        let key = "bookmark-test-\(UUID().uuidString)"
        defer { BookmarkStore.remove(key) }

        XCTAssertFalse(BookmarkStore.exists(key))
        let marks = [
            RecordingBookmark(time: 42.0, note: "  关键预算  "),
            RecordingBookmark(time: 10.5, note: "开场")
        ]
        try BookmarkStore.save(marks, for: key)
        XCTAssertTrue(BookmarkStore.exists(key))

        let loaded = BookmarkStore.load(key)
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].time, 10.5, accuracy: 0.001)
        XCTAssertEqual(loaded[1].note, "关键预算")

        try BookmarkStore.save([], for: key)
        XCTAssertFalse(BookmarkStore.exists(key))
    }

    @MainActor
    func testFullTextTranscriptAndBookmarkSearch() {
        let url1 = URL(fileURLWithPath: "/tmp/rec1.m4a")
        let url2 = URL(fileURLWithPath: "/tmp/rec2.m4a")
        let rec1 = RecorderModel.Recording(url: url1, title: "产品周会", date: .now, category: nil)
        let rec2 = RecorderModel.Recording(url: url2, title: "客户沟通", date: .now, category: nil)

        let transcripts: [URL: TranscriptDocument] = [
            url1: TranscriptDocument(language: "zh-CN", cues: [
                TranscriptCue(start: 12, end: 18, text: "下季度预算需要重点评审"),
                TranscriptCue(start: 45, end: 52, text: "预算上限保持不变"),
                TranscriptCue(start: 80, end: 88, text: "第三条预算提及不超上限截断")
            ])
        ]
        let bookmarks: [URL: [RecordingBookmark]] = [
            url2: [RecordingBookmark(time: 30, note: "预算确认节点")]
        ]

        let matches = RecorderModel.searchRecordings([rec1, rec2], query: "预算", transcripts: transcripts, bookmarks: bookmarks)
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches[0].recording.url, url1)
        XCTAssertEqual(matches[0].transcriptHits.count, 2)
        XCTAssertEqual(matches[0].transcriptHits.first?.cue.start, 12)
        XCTAssertEqual(matches[1].recording.url, url2)
        XCTAssertEqual(matches[1].bookmarkHits.count, 1)

        let noMatches = RecorderModel.searchRecordings([rec1, rec2], query: "不存在的词", transcripts: transcripts, bookmarks: bookmarks)
        XCTAssertTrue(noMatches.isEmpty)
    }

    func testAIPayloadTemplatesAndTemporaryMarkdownFile() throws {
        let doc = TranscriptDocument(language: "zh-CN", cues: [
            TranscriptCue(start: 0, end: 5, text: "今天评审下季度的发布计划。"),
            TranscriptCue(start: 65, end: 72, text: "确认在周五前完成打包。")
        ])
        let marks = [RecordingBookmark(time: 65, note: "发版节点")]

        let md = doc.aiPayload(template: .structuredMarkdown, title: "产品周会", bookmarks: marks)
        XCTAssertTrue(md.hasPrefix("# 产品周会"))
        XCTAssertTrue(md.contains("## 重点标记"))
        XCTAssertTrue(md.contains("[01:05]"))
        XCTAssertTrue(md.contains("发版节点"))
        XCTAssertTrue(md.contains("[00:01:05] 确认在周五前完成打包。"))

        let meeting = doc.aiPayload(template: .meetingMinutes, title: "产品周会", bookmarks: marks)
        XCTAssertTrue(meeting.contains("会议纪要"))
        XCTAssertTrue(meeting.contains("Action Items"))
        XCTAssertTrue(meeting.contains("# 产品周会"))

        let course = doc.aiPayload(template: .courseNotes, title: "Swift 架构课", bookmarks: [])
        XCTAssertTrue(course.contains("学习笔记"))
        XCTAssertFalse(course.contains("## 重点标记"))

        let tempURL = try XCTUnwrap(doc.writeTemporaryMarkdown(title: "产品/周会:测试", bookmarks: marks))
        defer { try? FileManager.default.removeItem(at: tempURL) }
        XCTAssertEqual(tempURL.pathExtension, "md")
        let diskText = try String(contentsOf: tempURL, encoding: .utf8)
        XCTAssertTrue(diskText.contains("确认在周五前完成打包。"))
    }

    // MARK: - External Media Import

    func testMediaImportExtensionValidationAndWAVConversion() async throws {
        XCTAssertTrue(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/demo.mp4")))
        XCTAssertTrue(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/demo.MOV")))
        XCTAssertTrue(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/demo.mp3")))
        XCTAssertTrue(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/demo.wav")))
        XCTAssertTrue(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/demo.flac")))
        XCTAssertFalse(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/notes.pdf")))
        XCTAssertFalse(MediaImport.isSupported(url: URL(fileURLWithPath: "/tmp/image.png")))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiyin-import-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a real 0.5s WAV file and verify import converts it to a valid playable M4A
        let wavURL = dir.appendingPathComponent("sample.wav")
        let outFromWav = dir.appendingPathComponent("imported_wav.m4a")
        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 22_050) else {
            XCTFail("Failed to build WAV test buffer")
            return
        }
        buffer.frameLength = 22_050
        let ptr = buffer.floatChannelData![0]
        for i in 0..<22_050 { ptr[i] = Float(sin(2.0 * .pi * 440.0 * Double(i) / 44_100.0)) * 0.35 }
        do {
            let wavFile = try AVAudioFile(forWriting: wavURL, settings: pcmFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try wavFile.write(from: buffer)
            if #available(macOS 15.0, *) { wavFile.close() }
        }

        try await MediaImport.importFile(from: wavURL, to: outFromWav)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFromWav.path))
        let verifiedWav = try AVAudioFile(forReading: outFromWav)
        XCTAssertGreaterThan(verifiedWav.length, 15_000)

        // Verify direct M4A lossless copy path
        let copiedM4A = dir.appendingPathComponent("copied.m4a")
        try await MediaImport.importFile(from: outFromWav, to: copiedM4A)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedM4A.path))
    }

    // MARK: - Settings, Dual-Track Mix, Stems & Speaker Attribution

    @MainActor
    func testRecordingSettingsDefaultsAndPersistence() {
        let suiteName = "shiyin.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = RecordingSettings(defaults: defaults)
        XCTAssertEqual(settings.systemGain, 1.0, accuracy: 0.0001)
        XCTAssertEqual(settings.microphoneGain, 1.0, accuracy: 0.0001)
        XCTAssertFalse(settings.autoBalanceLoudness)
        XCTAssertFalse(settings.saveSeparateStems)
        XCTAssertTrue(settings.autoLabelDualTrackSpeakers, "Dual-track speaker labeling should default to enabled")
        XCTAssertEqual(settings.defaultLanguage, .mandarin)

        settings.systemGain = 1.35
        settings.microphoneGain = 0.8
        settings.autoBalanceLoudness = true
        settings.saveSeparateStems = true
        settings.autoLabelDualTrackSpeakers = false
        settings.defaultLanguage = .english

        let reloaded = RecordingSettings(defaults: defaults)
        XCTAssertEqual(reloaded.systemGain, 1.35, accuracy: 0.0001)
        XCTAssertEqual(reloaded.microphoneGain, 0.8, accuracy: 0.0001)
        XCTAssertTrue(reloaded.autoBalanceLoudness)
        XCTAssertTrue(reloaded.saveSeparateStems)
        XCTAssertFalse(reloaded.autoLabelDualTrackSpeakers)
        XCTAssertEqual(reloaded.defaultLanguage, .english)

        reloaded.resetAll()
        XCTAssertEqual(reloaded.systemGain, 1.0, accuracy: 0.0001)
        XCTAssertEqual(reloaded.microphoneGain, 1.0, accuracy: 0.0001)
        XCTAssertFalse(reloaded.autoBalanceLoudness)
        XCTAssertFalse(reloaded.saveSeparateStems)
        XCTAssertTrue(reloaded.autoLabelDualTrackSpeakers)
    }

    func testAutoBalanceMultipliersAndGainMixing() {
        // Mismatched tracks: system is 4x louder than microphone (0.20 vs 0.05) -> target 0.10
        let gains = RecordingMix.computeAutoBalanceMultipliers(systemActiveRMS: 0.20, microphoneActiveRMS: 0.05)
        XCTAssertLessThan(gains.system, 1.0)
        XCTAssertGreaterThan(gains.microphone, 1.0)
        XCTAssertEqual(gains.system * 0.20, gains.microphone * 0.05, accuracy: 0.02)

        // Single-sided silence falls back to neutral 1.0 / 1.0
        let fallback = RecordingMix.computeAutoBalanceMultipliers(systemActiveRMS: 0.20, microphoneActiveRMS: 0.0001)
        XCTAssertEqual(fallback.system, 1.0)
        XCTAssertEqual(fallback.microphone, 1.0)

        // Custom gain mix still respects soft-knee limiter
        let boosted = RecordingMix.mixSamples(0.6, 0.6, systemGain: 1.5, microphoneGain: 1.5)
        XCTAssertLessThan(boosted, 1.0)
        XCTAssertGreaterThan(boosted, 0.8)
    }

    func testSpeakerActivityProfileAttributionAndDocumentFormatting() throws {
        // System is much louder (0.30) during 0.0–1.0s; mic is quieter (0.06) during 1.0–2.0s.
        // Normalized attribution should accurately separate "对方" vs "我" despite the 5x loudness gap.
        let sysRMS = Array(repeating: Float(0.30), count: 10) + Array(repeating: Float(0.001), count: 10)
        let micRMS = Array(repeating: Float(0.001), count: 10) + Array(repeating: Float(0.06), count: 10)
        let profile = SpeakerActivityProfile(binDuration: 0.1, systemRMS: sysRMS, microphoneRMS: micRMS)

        let rawCues = [
            TranscriptCue(start: 0.1, end: 0.9, text: "你好，听得见吗？"),
            TranscriptCue(start: 1.1, end: 1.9, text: "听得很清楚，我们开始吧。")
        ]
        let attributed = profile.attribute(cues: rawCues)
        XCTAssertEqual(attributed[0].speaker, .other)
        XCTAssertEqual(attributed[1].speaker, .me)

        let doc = TranscriptDocument(language: "zh-CN", cues: attributed)
        XCTAssertTrue(doc.hasSpeakerLabels)
        XCTAssertTrue(doc.plainText.contains("[对方] 你好，听得见吗？"))
        XCTAssertTrue(doc.plainText.contains("[我] 听得很清楚，我们开始吧。"))
        XCTAssertTrue(doc.subtitles.contains("[我] 听得很清楚，我们开始吧。"))

        let md = doc.structuredMarkdown(title: "双轨访谈")
        XCTAssertTrue(md.contains("说话人标注"))
        XCTAssertTrue(md.contains("**对方**：你好，听得见吗？"))
        XCTAssertTrue(md.contains("**我**：听得很清楚，我们开始吧。"))

        // Backward compatibility: decoding legacy JSON without `speaker` succeeds with nil speaker
        let legacyJSON = #"{"language":"zh-CN","cues":[{"start":0,"end":2,"text":"旧版转写"}]}"#
        let decoded = try JSONDecoder().decode(TranscriptDocument.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.cues.count, 1)
        XCTAssertNil(decoded.cues[0].speaker)
    }

    func testDualTrackMixGeneratesAlignedStemsAndSpeakerProfile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiyin-mix-stems-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sysURL = dir.appendingPathComponent("sys.wav")
        let micURL = dir.appendingPathComponent("mic.wav")
        let mixedURL = dir.appendingPathComponent("mixed.m4a")

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false),
              let sysBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000),
              let micBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000) else {
            XCTFail("Failed to build mix buffers")
            return
        }
        sysBuf.frameLength = 48_000
        micBuf.frameLength = 48_000

        // First 0.5s: system active; second 0.5s: microphone active
        for i in 0..<48_000 {
            let t = Double(i) / 48_000.0
            let sVal: Float = i < 24_000 ? Float(sin(2.0 * .pi * 440.0 * t)) * 0.25 : 0
            let mVal: Float = i >= 24_000 ? Float(sin(2.0 * .pi * 660.0 * t)) * 0.10 : 0
            sysBuf.floatChannelData![0][i] = sVal
            sysBuf.floatChannelData![1][i] = sVal
            micBuf.floatChannelData![0][i] = mVal
            micBuf.floatChannelData![1][i] = mVal
        }
        do {
            let f1 = try AVAudioFile(forWriting: sysURL, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try f1.write(from: sysBuf)
            let f2 = try AVAudioFile(forWriting: micURL, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try f2.write(from: micBuf)
            if #available(macOS 15.0, *) {
                f1.close()
                f2.close()
            }
        }

        var metrics = CaptureMetrics()
        metrics.wroteAudio = true
        metrics.receivedSignal = true
        let sysTrack = CapturedTrack(url: sysURL, metrics: metrics, status: noErr)
        let micTrack = CapturedTrack(url: micURL, metrics: metrics, status: noErr)

        let config = MixConfiguration(
            systemGain: 1.0,
            microphoneGain: 1.2,
            autoBalanceLoudness: true,
            saveSeparateStems: true,
            collectSpeakerProfile: true
        )

        let output = try await RecordingMix.save(system: sysTrack, microphone: micTrack, destination: mixedURL, configuration: config)
        defer { output.stagedStems?.cleanup() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: mixedURL.path))
        let stems = try XCTUnwrap(output.stagedStems)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stems.systemURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stems.microphoneURL.path))

        let profile = try XCTUnwrap(output.speakerProfile)
        let attributed = profile.attribute(cues: [
            TranscriptCue(start: 0.05, end: 0.45, text: "对方先说"),
            TranscriptCue(start: 0.55, end: 0.95, text: "我接着说")
        ])
        XCTAssertEqual(attributed[0].speaker, .other)
        XCTAssertEqual(attributed[1].speaker, .me)
    }

    func testActiveCueIndexSyncedPlaybackResolution() {
        let cues = [
            TranscriptCue(start: 2.0, end: 5.0, text: "第一句", speaker: .other),
            TranscriptCue(start: 8.0, end: 12.0, text: "第二句", speaker: .me),
            TranscriptCue(start: 10.5, end: 14.0, text: "重叠插话", speaker: .other),
            TranscriptCue(start: 16.0, end: 20.0, text: "结尾", speaker: .me)
        ]
        let doc = TranscriptDocument(language: "zh-CN", cues: cues)

        // Before first cue starts
        XCTAssertNil(doc.activeCueIndex(at: 0.5))
        // Inside first cue
        XCTAssertEqual(doc.activeCueIndex(at: 3.2), 0)
        // Pause gap between cue 0 and cue 1 retains cue 0 for reading continuity
        XCTAssertEqual(doc.activeCueIndex(at: 6.5), 0)
        // Inside cue 1 before overlap
        XCTAssertEqual(doc.activeCueIndex(at: 9.0), 1)
        // Overlapping region shifts focus to the newly started speaker (cue 2)
        XCTAssertEqual(doc.activeCueIndex(at: 11.2), 2)
        // After final cue ends stays on final cue
        XCTAssertEqual(doc.activeCueIndex(at: 25.0), 3)
    }

    // MARK: - Translation Compatibility & Bilingual Transcripts

    func testTranslationLanguageMatchingAndRecommendations() {
        XCTAssertTrue(TranslationLanguage.simplifiedChinese.isSameLanguage(as: .mandarin))
        XCTAssertTrue(TranslationLanguage.simplifiedChinese.isSameLanguage(asSourceIdentifier: "zh-CN"))
        XCTAssertFalse(TranslationLanguage.english.isSameLanguage(as: .mandarin))
        XCTAssertTrue(TranslationLanguage.english.isSameLanguage(as: .english))
        XCTAssertTrue(TranslationLanguage.japanese.isSameLanguage(as: .japanese))

        XCTAssertEqual(TranslationLanguage.recommendedTarget(for: .mandarin), .english)
        XCTAssertEqual(TranslationLanguage.recommendedTarget(for: .english), .simplifiedChinese)
        XCTAssertEqual(TranslationLanguage.recommendedTarget(for: .japanese), .simplifiedChinese)
    }

    @MainActor
    func testBilingualTranscriptFormattingSearchAndBackwardCompatibility() throws {
        let baseDoc = TranscriptDocument(language: "en-US", cues: [
            TranscriptCue(start: 0, end: 4, text: "Let's review the release roadmap.", speaker: .other),
            TranscriptCue(start: 4.5, end: 8, text: "We can ship on Friday.", speaker: .me)
        ])
        XCTAssertFalse(baseDoc.hasTranslations)

        let bilingual = baseDoc.applyingTranslations(
            [0: "我们来评审发布路线图。", 1: "我们可以在周五发版。"],
            targetLanguage: .simplifiedChinese
        )
        XCTAssertTrue(bilingual.hasTranslations)
        XCTAssertEqual(bilingual.translatedLanguage, "zh-Hans")
        XCTAssertEqual(bilingual.cues[0].displayText(for: .original), "Let's review the release roadmap.")
        XCTAssertEqual(bilingual.cues[0].displayText(for: .translated), "我们来评审发布路线图。")

        XCTAssertTrue(bilingual.plainText.contains("我们来评审发布路线图。"))
        XCTAssertTrue(bilingual.subtitles.contains("我们可以在周五发版。"))

        let md = bilingual.structuredMarkdown(title: "Sync Call")
        XCTAssertTrue(md.contains("双语翻译"))
        XCTAssertTrue(md.contains("> 我们来评审发布路线图。"))

        // Bilingual full-text search matches translated Chinese keyword on an English recording
        let url = URL(fileURLWithPath: "/tmp/sync-call.m4a")
        let rec = RecorderModel.Recording(url: url, title: "Sync Call", date: .now, category: nil)
        let hits = RecorderModel.searchRecordings([rec], query: "路线图", transcripts: [url: bilingual], bookmarks: [:])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].transcriptHits.count, 1)

        // Codable roundtrip & clearing translations
        let encoded = try JSONEncoder().encode(bilingual)
        let decoded = try JSONDecoder().decode(TranscriptDocument.self, from: encoded)
        XCTAssertEqual(decoded.cues[1].translatedText, "我们可以在周五发版。")

        let cleared = decoded.clearingTranslations()
        XCTAssertFalse(cleared.hasTranslations)
        XCTAssertNil(cleared.translatedLanguage)
        XCTAssertNil(cleared.cues[0].translatedText)
    }

    @MainActor
    func testTranslationSettingsDefaultsAndPersistence() {
        let suite = "shiyin.tests.translation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = RecordingSettings(defaults: defaults)
        XCTAssertFalse(settings.liveTranslationEnabled)
        XCTAssertEqual(settings.translationTargetLanguage, .simplifiedChinese)

        settings.liveTranslationEnabled = true
        settings.translationTargetLanguage = .japanese

        let reloaded = RecordingSettings(defaults: defaults)
        XCTAssertTrue(reloaded.liveTranslationEnabled)
        XCTAssertEqual(reloaded.translationTargetLanguage, .japanese)
    }
}
