import Foundation

enum TranscriptSpeaker: String, Codable, Equatable, Sendable {
    case me
    case other

    var label: String {
        switch self {
        case .me: "我"
        case .other: "对方"
        }
    }
}

struct TranscriptCue: Codable, Identifiable, Equatable, Sendable {
    var id: String { "\(start)-\(end)-\(speaker?.rawValue ?? "")" }
    let start: Double
    let end: Double
    let text: String
    let speaker: TranscriptSpeaker?
    let translatedText: String?

    init(
        start: Double,
        end: Double,
        text: String,
        speaker: TranscriptSpeaker? = nil,
        translatedText: String? = nil
    ) {
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
        self.translatedText = translatedText
    }

    var timestamp: String { Self.timecode(start, milliseconds: false) }

    var speakerPrefixedText: String {
        guard let speaker else { return text }
        return "[\(speaker.label)] \(text)"
    }

    var bilingualSpeakerPrefixedText: String {
        guard let translatedText, !translatedText.isEmpty else { return speakerPrefixedText }
        return "\(speakerPrefixedText)\n\(translatedText)"
    }

    func displayText(for mode: TranscriptDisplayMode) -> String {
        switch mode {
        case .original: text
        case .translated: translatedText?.isEmpty == false ? translatedText! : text
        case .bilingual: text
        }
    }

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
    let translatedLanguage: String?

    init(language: String, cues: [TranscriptCue], translatedLanguage: String? = nil) {
        self.language = language
        self.cues = cues
        self.translatedLanguage = translatedLanguage
    }

    var hasSpeakerLabels: Bool { cues.contains { $0.speaker != nil } }
    var hasTranslations: Bool {
        translatedLanguage != nil && cues.contains { !($0.translatedText?.isEmpty ?? true) }
    }

    var translatedLanguageLabel: String? {
        guard let translatedLanguage else { return nil }
        return TranslationLanguage(rawValue: translatedLanguage)?.label ?? translatedLanguage
    }

    func applyingTranslations(_ map: [Int: String], targetLanguage: TranslationLanguage) -> TranscriptDocument {
        let updated = cues.enumerated().map { index, cue in
            TranscriptCue(
                start: cue.start,
                end: cue.end,
                text: cue.text,
                speaker: cue.speaker,
                translatedText: map[index] ?? cue.translatedText
            )
        }
        return TranscriptDocument(
            language: language,
            cues: updated,
            translatedLanguage: targetLanguage.rawValue
        )
    }

    func clearingTranslations() -> TranscriptDocument {
        let cleared = cues.map { cue in
            TranscriptCue(start: cue.start, end: cue.end, text: cue.text, speaker: cue.speaker, translatedText: nil)
        }
        return TranscriptDocument(language: language, cues: cleared, translatedLanguage: nil)
    }

    /// Returns the cue index that best corresponds to the current playback time.
    /// Prefers the latest-starting cue actively spanning `time`, and falls back
    /// to the most recently started cue during natural speech pauses.
    func activeCueIndex(at time: TimeInterval) -> Int? {
        Self.activeCueIndex(in: cues, at: time)
    }

    static func activeCueIndex(in cues: [TranscriptCue], at time: TimeInterval) -> Int? {
        guard !cues.isEmpty, time.isFinite else { return nil }
        var activeSpanMatch: Int?
        var latestStartedMatch: Int?
        for (index, cue) in cues.enumerated() where time >= cue.start {
            latestStartedMatch = index
            if time <= cue.end {
                activeSpanMatch = index
            }
        }
        return activeSpanMatch ?? latestStartedMatch
    }

    var plainText: String { cues.map(\.bilingualSpeakerPrefixedText).joined(separator: "\n") }

    var subtitles: String {
        cues.enumerated().map { index, cue in
            let nextStart = index + 1 < cues.count ? cues[index + 1].start : .infinity
            let end = max(cue.start + 0.001, min(cue.end, nextStart))
            return "\(index + 1)\n\(TranscriptCue.timecode(cue.start)) --> \(TranscriptCue.timecode(end))\n\(cue.bilingualSpeakerPrefixedText)"
        }.joined(separator: "\n\n") + "\n"
    }

    func structuredMarkdown(title: String, date: Date? = nil, bookmarks: [RecordingBookmark] = []) -> String {
        var lines: [String] = ["# \(title)"]
        var meta: [String] = []
        if let date {
            meta.append("录制时间：\(date.formatted(date: .abbreviated, time: .shortened))")
        }
        let langLabel = TranscriptLanguage(rawValue: language)?.label ?? language
        meta.append("转写语言：\(langLabel)")
        if hasTranslations, let translatedLabel = translatedLanguageLabel {
            meta.append("双语翻译：\(langLabel) → \(translatedLabel)")
        }
        if hasSpeakerLabels {
            meta.append("说话人标注：自动区分「我（麦克风）/ 对方（系统声音）」")
        }
        if !bookmarks.isEmpty {
            meta.append("重点标记：\(bookmarks.count) 处")
        }
        lines.append(meta.map { "- \($0)" }.joined(separator: "\n"))

        if !bookmarks.isEmpty {
            lines.append("## 重点标记")
            let markLines = bookmarks.sorted { $0.time < $1.time }.map { mark in
                mark.note.isEmpty ? "- `[\(mark.timestamp)]`" : "- `[\(mark.timestamp)]` \(mark.note)"
            }
            lines.append(markLines.joined(separator: "\n"))
        }

        lines.append("## 完整转写")
        let body = cues.map { cue in
            let originalLine: String
            if let speaker = cue.speaker {
                originalLine = "[\(cue.timestamp)] **\(speaker.label)**：\(cue.text)"
            } else {
                originalLine = "[\(cue.timestamp)] \(cue.text)"
            }
            if let translated = cue.translatedText, !translated.isEmpty {
                return "\(originalLine)\n  > \(translated)"
            }
            return originalLine
        }.joined(separator: "\n")
        lines.append(body)
        return lines.joined(separator: "\n\n") + "\n"
    }

    func aiPayload(template: AIPromptTemplate, title: String, date: Date? = nil, bookmarks: [RecordingBookmark] = []) -> String {
        let markdown = structuredMarkdown(title: title, date: date, bookmarks: bookmarks)
        guard let instruction = template.instruction else { return markdown }
        return "\(instruction)\n\n---\n\n\(markdown)"
    }

    func writeTemporaryMarkdown(title: String, date: Date? = nil, bookmarks: [RecordingBookmark] = []) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiyin-ai-share", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanTitle = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = cleanTitle.isEmpty ? "转写文稿" : String(cleanTitle.prefix(60))
        let url = directory.appendingPathComponent("\(baseName).md")
        let content = structuredMarkdown(title: title, date: date, bookmarks: bookmarks)
        do {
            try Data(content.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

enum AIPromptTemplate: String, CaseIterable, Sendable {
    case structuredMarkdown
    case meetingMinutes
    case courseNotes

    var title: String {
        switch self {
        case .structuredMarkdown: "结构化 Markdown（纯文稿，适配已有上下文）"
        case .meetingMinutes: "「会议纪要」提示词"
        case .courseNotes: "「课程 / 培训笔记」提示词"
        }
    }

    var shortLabel: String {
        switch self {
        case .structuredMarkdown: "结构化 Markdown"
        case .meetingMinutes: "会议纪要提示词"
        case .courseNotes: "课程笔记提示词"
        }
    }

    var instruction: String? {
        switch self {
        case .structuredMarkdown:
            return nil
        case .meetingMinutes:
            return """
            请根据以下录音转写文稿（含重点标记与时间码），帮我整理一份清晰、可直接分享的中文会议纪要：
            1. 会议主题与一句话总结
            2. 核心结论与关键决策（尽量标注原录音时间码）
            3. 待确认事项 / 分歧点（如有）
            4. 行动项（Action Items：明确事项、负责人、时间节点）
            如有「重点标记」部分，请重点覆盖对应时间点附近的讨论。
            """
        case .courseNotes:
            return """
            请根据以下课程/培训录音转写文稿（含重点标记与时间码），帮我整理一份结构化的中文学习笔记：
            1. 课程主旨与知识大纲
            2. 核心概念与方法论拆解（尽量标注原录音时间码，方便回听）
            3. 重点标记回顾与金句摘录
            4. 3–5 道自测复盘问题
            """
        }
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
