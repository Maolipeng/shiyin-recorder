import Foundation

// MARK: - Aligned Dual-Track Stems Storage

struct RecordingStems: Equatable, Sendable {
    let directory: URL
    let systemURL: URL
    let microphoneURL: URL
}

struct StagedStems: Sendable {
    let directory: URL
    let systemURL: URL
    let microphoneURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

enum StemStore {
    static let systemFileName = "system.m4a"
    static let microphoneFileName = "microphone.m4a"

    static func exists(_ key: String) -> Bool {
        load(key) != nil
    }

    static func load(_ key: String) -> RecordingStems? {
        let dir = directory(for: key)
        let sys = dir.appendingPathComponent(systemFileName)
        let mic = dir.appendingPathComponent(microphoneFileName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: sys.path), fm.fileExists(atPath: mic.path) else { return nil }
        return RecordingStems(directory: dir, systemURL: sys, microphoneURL: mic)
    }

    @discardableResult
    static func save(staged: StagedStems, for key: String) throws -> RecordingStems {
        let targetDir = directory(for: key)
        let fm = FileManager.default
        try fm.createDirectory(at: targetDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: targetDir.path) {
            try fm.removeItem(at: targetDir)
        }
        try fm.moveItem(at: staged.directory, to: targetDir)
        return RecordingStems(
            directory: targetDir,
            systemURL: targetDir.appendingPathComponent(systemFileName),
            microphoneURL: targetDir.appendingPathComponent(microphoneFileName)
        )
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: directory(for: key))
    }

    static func export(_ stems: RecordingStems, title: String, to destinationFolder: URL) throws -> (system: URL, microphone: URL) {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let cleanTitle = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanTitle.isEmpty ? "录音分轨" : cleanTitle
        let sysDest = uniqueURL(in: destinationFolder, baseName: "\(base)（系统内录）", ext: "m4a")
        let micDest = uniqueURL(in: destinationFolder, baseName: "\(base)（麦克风）", ext: "m4a")
        try fm.copyItem(at: stems.systemURL, to: sysDest)
        try fm.copyItem(at: stems.microphoneURL, to: micDest)
        return (sysDest, micDest)
    }

    private static func uniqueURL(in folder: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) \(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    private static func directory(for key: String) -> URL {
        AppStorage.migrateLegacyDirectoriesIfNeeded()
        return AppStorage.appSupportFolder
            .appendingPathComponent("Stems", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }
}

// MARK: - Dual-Track Speaker Activity Profile

/// Lightweight 100ms-resolution RMS activity envelope for system audio vs. microphone.
/// Enables accurate "我 / 对方" speaker attribution without keeping full duplicate audio stems.
struct SpeakerActivityProfile: Codable, Equatable, Sendable {
    static let defaultBinDuration: Double = 0.1
    static let activeNoiseFloor: Float = 0.004

    let binDuration: Double
    /// Quantized RMS amplitudes (0...10000 representing 0.0...1.0) for compact storage.
    let systemLevels: [UInt16]
    let microphoneLevels: [UInt16]

    init(binDuration: Double = Self.defaultBinDuration, systemRMS: [Float], microphoneRMS: [Float]) {
        self.binDuration = max(0.02, binDuration)
        self.systemLevels = systemRMS.map { Self.quantize($0) }
        self.microphoneLevels = microphoneRMS.map { Self.quantize($0) }
    }

    static func quantize(_ rms: Float) -> UInt16 {
        guard rms.isFinite, rms > 0 else { return 0 }
        let clamped = min(1.0, max(0.0, rms))
        return UInt16((clamped * 10_000).rounded())
    }

    private static func dequantize(_ value: UInt16) -> Float {
        Float(value) / 10_000.0
    }

    /// Reference active-speech loudness (85th percentile of active bins) so a quieter mic
    /// and a louder system call still compare fairly when attributing speaker ownership.
    private static func referenceLoudness(for levels: [UInt16]) -> Float? {
        let active = levels.map(dequantize).filter { $0 >= activeNoiseFloor }.sorted()
        guard !active.isEmpty else { return nil }
        let idx = min(active.count - 1, Int(Double(active.count - 1) * 0.85))
        return max(activeNoiseFloor, active[idx])
    }

    func attribute(cues: [TranscriptCue]) -> [TranscriptCue] {
        guard !cues.isEmpty else { return cues }
        let count = max(systemLevels.count, microphoneLevels.count)
        guard count > 0 else { return cues }

        let sysRef = Self.referenceLoudness(for: systemLevels)
        let micRef = Self.referenceLoudness(for: microphoneLevels)
        guard sysRef != nil || micRef != nil else { return cues }

        return cues.map { cue in
            let speaker = classify(start: cue.start, end: cue.end, sysRef: sysRef, micRef: micRef)
            return TranscriptCue(
                start: cue.start,
                end: cue.end,
                text: cue.text,
                speaker: speaker ?? cue.speaker,
                translatedText: cue.translatedText
            )
        }
    }

    func classify(start: Double, end: Double, sysRef: Float?, micRef: Float?) -> TranscriptSpeaker? {
        let totalBins = max(systemLevels.count, microphoneLevels.count)
        guard totalBins > 0 else { return nil }

        let clampedStart = max(0, start)
        let clampedEnd = max(clampedStart + binDuration * 0.5, end)
        let firstBin = min(totalBins - 1, max(0, Int(floor(clampedStart / binDuration))))
        let lastBin = min(totalBins - 1, max(firstBin, Int(ceil(clampedEnd / binDuration)) - 1))

        var sysSum: Float = 0
        var micSum: Float = 0
        var sysActiveBins = 0
        var micActiveBins = 0
        let span = max(1, lastBin - firstBin + 1)

        for idx in firstBin...lastBin {
            let s = idx < systemLevels.count ? Self.dequantize(systemLevels[idx]) : 0
            let m = idx < microphoneLevels.count ? Self.dequantize(microphoneLevels[idx]) : 0
            sysSum += s
            micSum += m
            if s >= Self.activeNoiseFloor { sysActiveBins += 1 }
            if m >= Self.activeNoiseFloor { micActiveBins += 1 }
        }

        let meanSys = sysSum / Float(span)
        let meanMic = micSum / Float(span)

        // If only one track ever had speech in this recording, attribute directly when it has energy.
        if sysRef == nil, micRef != nil {
            return micActiveBins > 0 || meanMic >= Self.activeNoiseFloor * 0.5 ? .me : nil
        }
        if micRef == nil, sysRef != nil {
            return sysActiveBins > 0 || meanSys >= Self.activeNoiseFloor * 0.5 ? .other : nil
        }

        guard let sysRef, let micRef else { return nil }

        let normSys = meanSys / sysRef
        let normMic = meanMic / micRef

        // Require at least minimal signal on the winning track.
        let minNormalizedThreshold: Float = 0.04
        if normMic < minNormalizedThreshold && normSys < minNormalizedThreshold {
            if micActiveBins == 0 && sysActiveBins == 0 { return nil }
        }

        if normMic >= normSys {
            return meanMic >= Self.activeNoiseFloor * 0.5 || micActiveBins > 0 ? .me : (sysActiveBins > 0 ? .other : nil)
        } else {
            return meanSys >= Self.activeNoiseFloor * 0.5 || sysActiveBins > 0 ? .other : (micActiveBins > 0 ? .me : nil)
        }
    }
}

enum SpeakerProfileStore {
    static func load(_ key: String) -> SpeakerActivityProfile? {
        guard let data = try? Data(contentsOf: file(for: key)) else { return nil }
        return try? JSONDecoder().decode(SpeakerActivityProfile.self, from: data)
    }

    static func save(_ profile: SpeakerActivityProfile, for key: String) throws {
        let url = file(for: key)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(profile).write(to: url, options: .atomic)
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(for: key))
    }

    private static func file(for key: String) -> URL {
        AppStorage.migrateLegacyDirectoriesIfNeeded()
        return AppStorage.appSupportFolder
            .appendingPathComponent("SpeakerProfiles", isDirectory: true)
            .appendingPathComponent("\(key).json")
    }
}
