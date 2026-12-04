import Foundation

struct TranscriptCue: Codable, Identifiable, Equatable, Sendable {
    var id: Double { start }
    let start: Double
    let end: Double
    let text: String

    var timestamp: String { Self.timecode(start, milliseconds: false) }

    static func timecode(_ time: Double, milliseconds: Bool = true) -> String {
        let value = max(0, Int((time * 1000).rounded()))
        let seconds = value / 1000
        let clock = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        return milliseconds ? clock + String(format: ",%03d", value % 1000) : clock
    }
}

struct TranscriptDocument: Codable, Sendable {
    let language: String
    let cues: [TranscriptCue]

    var plainText: String { cues.map(\.text).joined(separator: "\n") }

    var subtitles: String {
        cues.enumerated().map { index, cue in
            let nextStart = index + 1 < cues.count ? cues[index + 1].start : .infinity
            let end = max(cue.start + 0.001, min(cue.end, nextStart))
            return "\(index + 1)\n\(TranscriptCue.timecode(cue.start)) --> \(TranscriptCue.timecode(end))\n\(cue.text)"
        }.joined(separator: "\n\n") + "\n"
    }
}

enum AppStorage {
    static let appName = "拾音"
    static let legacyAppName = "内录"

    static var recordingsFolder: URL {
        URL.musicDirectory.appendingPathComponent(appName, isDirectory: true)
    }

    static var legacyRecordingsFolder: URL {
        URL.musicDirectory.appendingPathComponent(legacyAppName, isDirectory: true)
    }

    static var appSupportFolder: URL {
        URL.applicationSupportDirectory.appendingPathComponent(appName, isDirectory: true)
    }

    static var legacyAppSupportFolder: URL {
        URL.applicationSupportDirectory.appendingPathComponent(legacyAppName, isDirectory: true)
    }

    private static let migratedOnce: Void = {
        migrateDirectory(from: legacyRecordingsFolder, to: recordingsFolder)
        migrateDirectory(from: legacyAppSupportFolder, to: appSupportFolder)
    }()

    static func migrateLegacyDirectoriesIfNeeded() {
        _ = migratedOnce
    }

    /// Safely migrates an existing directory from `legacy` to `target` on the same volume,
    /// preserving file inodes and creation dates so transcript keys remain linked.
    static func migrateDirectory(from legacy: URL, to target: URL, fileManager: FileManager = .default) {
        var legacyIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &legacyIsDir),
              legacyIsDir.boolValue else {
            return
        }

        var targetIsDir: ObjCBool = false
        if !fileManager.fileExists(atPath: target.path, isDirectory: &targetIsDir) {
            do {
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: legacy, to: target)
            } catch {
                // Leave legacy folder intact if move fails so no user data is lost.
            }
            return
        }

        guard targetIsDir.boolValue else { return }
        mergeDirectoryContents(from: legacy, into: target, fileManager: fileManager)
        removeDirectoryIfEffectivelyEmpty(legacy, fileManager: fileManager)
    }

    private static func mergeDirectoryContents(from source: URL, into destination: URL, fileManager: FileManager) {
        guard let items = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            if name == ".DS_Store" { continue }
            let targetItem = destination.appendingPathComponent(name)
            var sourceIsDir: ObjCBool = false
            var targetIsDir: ObjCBool = false
            let sourceExists = fileManager.fileExists(atPath: item.path, isDirectory: &sourceIsDir)
            guard sourceExists else { continue }

            if fileManager.fileExists(atPath: targetItem.path, isDirectory: &targetIsDir) {
                if sourceIsDir.boolValue && targetIsDir.boolValue {
                    mergeDirectoryContents(from: item, into: targetItem, fileManager: fileManager)
                    removeDirectoryIfEffectivelyEmpty(item, fileManager: fileManager)
                }
            } else {
                try? fileManager.moveItem(at: item, to: targetItem)
            }
        }
    }

    private static func removeDirectoryIfEffectivelyEmpty(_ directory: URL, fileManager: FileManager) {
        guard let remaining = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        let meaningful = remaining.filter { $0.lastPathComponent != ".DS_Store" }
        guard meaningful.isEmpty else { return }
        for item in remaining where item.lastPathComponent == ".DS_Store" {
            try? fileManager.removeItem(at: item)
        }
        try? fileManager.removeItem(at: directory)
    }
}

enum TranscriptStore {
    static func key(for audio: URL) throws -> String {
        let properties = try FileManager.default.attributesOfItem(atPath: audio.path)
        guard let file = properties[.systemFileNumber] as? NSNumber,
              let device = properties[.systemNumber] as? NSNumber,
              let created = properties[.creationDate] as? Date else {
            throw RecordingError("无法识别这份录音文件。")
        }
        // A rename or a move to another category on the same volume keeps the same transcript.
        let time = Int64(created.timeIntervalSince1970 * 1000)
        return "\(device)-\(file)-\(time)"
    }

    static func exists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: file(for: key).path)
    }

    static func load(_ key: String) -> TranscriptDocument? {
        guard let data = try? Data(contentsOf: file(for: key)) else { return nil }
        return try? JSONDecoder().decode(TranscriptDocument.self, from: data)
    }

    static func save(_ document: TranscriptDocument, for key: String) throws {
        let url = file(for: key)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: url, options: .atomic)
    }

    static func remove(_ key: String) {
        try? FileManager.default.removeItem(at: file(for: key))
    }

    private static func file(for key: String) -> URL {
        AppStorage.migrateLegacyDirectoriesIfNeeded()
        return AppStorage.appSupportFolder
            .appendingPathComponent("Transcripts", isDirectory: true)
            .appendingPathComponent("\(key).json")
    }
}
