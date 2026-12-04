import Foundation
import Observation

struct LiveTranscriptEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    var translatedText: String?
}

@MainActor @Observable
final class TranscriptionModel {
    enum State {
        case preparing, transcribing, ready(TranscriptDocument), failed(String)
    }

    struct LiveSummary: Sendable {
        let language: TranscriptLanguage
        let cues: [TranscriptCue]
        let translatedLanguage: TranslationLanguage?
    }

    var liveEnabled = false
    var language = TranscriptLanguage.mandarin
    private(set) var liveStatus = ""
    private(set) var liveTranslationStatus = ""
    private(set) var liveEntries: [LiveTranscriptEntry] = []
    private(set) var partialLine = ""
    private(set) var partialTranslatedLine = ""
    private(set) var documents: [String: State] = [:]

    var liveLines: [String] { liveEntries.map(\.text) }

    var pendingCount: Int {
        documents.values.count { state in
            switch state {
            case .preparing, .transcribing: true
            default: false
            }
        }
    }

    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveOperation: UUID?
    @ObservationIgnored private var liveStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var liveCues: [(entryID: UUID, cue: TranscriptCue)] = []
    @ObservationIgnored private var recordingLanguage: TranscriptLanguage?
    @ObservationIgnored private var activeLiveTargetLanguage: TranslationLanguage?
    @ObservationIgnored private var liveTranslationContinuation: AsyncStream<LiveTranslationJob>.Continuation?
    @ObservationIgnored private var partialTranslateDebounce: Task<Void, Never>?
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var activeFileKey: String?
    @ObservationIgnored private var queued: [(key: String, url: URL, language: TranscriptLanguage, labelDualTrackSpeakers: Bool)] = []

    func beginLive(_ feed: LiveAudioFeed, language: TranscriptLanguage) {
        guard #available(macOS 26.0, *) else { return }
        liveTask?.cancel()
        partialTranslateDebounce?.cancel()
        partialTranslateDebounce = nil
        let operation = UUID()
        liveOperation = operation
        liveStartedAt = .now
        liveCues = []
        recordingLanguage = language
        liveStatus = "正在准备系统语音模型…"
        liveTranslationStatus = ""
        liveEntries = []
        partialLine = ""
        partialTranslatedLine = ""
        liveTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                _ = try await NativeTranscription.run(input: .live(feed), language: language) { [weak self] in
                    await self?.markLiveReady(operation)
                } update: { [weak self] update in
                    await self?.receiveLive(update, operation: operation)
                }
            } catch {
                if !Task.isCancelled { await self?.failLive(error.localizedDescription, operation: operation) }
            }
        }
    }

    func endLive() -> LiveSummary? {
        guard let previous = recordingLanguage else { return nil }
        partialTranslateDebounce?.cancel()
        partialTranslateDebounce = nil
        liveTranslationContinuation?.finish()
        liveTranslationContinuation = nil

        var collected = liveCues.map(\.cue)
        let trailing = partialLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            let nowElapsed = liveElapsedSeconds()
            let start = max(collected.last?.end ?? 0, max(0, nowElapsed - 2))
            let end = max(start + 0.5, nowElapsed)
            let trailingTranslation = partialTranslatedLine.trimmingCharacters(in: .whitespacesAndNewlines)
            collected.append(TranscriptCue(
                start: start,
                end: end,
                text: trailing,
                translatedText: trailingTranslation.isEmpty ? nil : trailingTranslation
            ))
        }
        let targetLang = collected.contains(where: { !($0.translatedText?.isEmpty ?? true) })
            ? activeLiveTargetLanguage
            : nil

        recordingLanguage = nil
        activeLiveTargetLanguage = nil
        liveOperation = nil
        liveStartedAt = nil
        liveCues = []
        partialLine = ""
        partialTranslatedLine = ""
        liveTranslationStatus = ""
        liveTask?.cancel()
        liveTask = nil
        return LiveSummary(language: previous, cues: collected, translatedLanguage: targetLang)
    }

    // MARK: - Live Translation Stream Bridge

    func beginLiveTranslationStream(targetLanguage: TranslationLanguage) -> AsyncStream<LiveTranslationJob> {
        liveTranslationContinuation?.finish()
        activeLiveTargetLanguage = targetLanguage
        liveTranslationStatus = "正在准备实时翻译…"
        return AsyncStream<LiveTranslationJob> { continuation in
            self.liveTranslationContinuation = continuation
            // Backfill any finalized lines that arrived just before the session became ready
            for entry in self.liveEntries where entry.translatedText == nil {
                continuation.yield(LiveTranslationJob(entryID: entry.id, text: entry.text, isPartial: false))
            }
            let currentPartial = self.partialLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentPartial.isEmpty {
                continuation.yield(LiveTranslationJob(entryID: nil, text: currentPartial, isPartial: true))
            }
        }
    }

    func setLiveTranslationStatus(_ status: String) {
        liveTranslationStatus = status
    }

    func applyLiveTranslation(entryID: UUID?, isPartial: Bool, translatedText: String) {
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isPartial {
            guard !partialLine.isEmpty else { return }
            partialTranslatedLine = trimmed
            return
        }
        guard let entryID else { return }
        if let idx = liveEntries.firstIndex(where: { $0.id == entryID }) {
            liveEntries[idx].translatedText = trimmed
        }
        if let cueIdx = liveCues.firstIndex(where: { $0.entryID == entryID }) {
            let existing = liveCues[cueIdx].cue
            liveCues[cueIdx].cue = TranscriptCue(
                start: existing.start,
                end: existing.end,
                text: existing.text,
                speaker: existing.speaker,
                translatedText: trimmed
            )
        }
    }

    // MARK: - Document Storage & Batch Translation

    func storeLiveTranscript(
        _ cues: [TranscriptCue],
        language: TranscriptLanguage,
        translatedLanguage: TranslationLanguage? = nil,
        for audio: URL
    ) throws {
        let key = try TranscriptStore.key(for: audio)
        let document = TranscriptDocument(
            language: language.rawValue,
            cues: cues.sorted { $0.start < $1.start },
            translatedLanguage: translatedLanguage?.rawValue
        )
        try TranscriptStore.save(document, for: key)
        documents[key] = .ready(document)
    }

    func applyDocumentTranslations(
        _ translations: [Int: String],
        targetLanguage: TranslationLanguage,
        for key: String
    ) throws {
        guard case let .ready(existing) = documents[key] else { return }
        let updated = existing.applyingTranslations(translations, targetLanguage: targetLanguage)
        try TranscriptStore.save(updated, for: key)
        documents[key] = .ready(updated)
    }

    func clearDocumentTranslations(for key: String) throws {
        guard case let .ready(existing) = documents[key] else { return }
        let updated = existing.clearingTranslations()
        try TranscriptStore.save(updated, for: key)
        documents[key] = .ready(updated)
    }

    func load(_ key: String) {
        guard documents[key] == nil, let saved = TranscriptStore.load(key) else { return }
        documents[key] = .ready(saved)
    }

    func removeCached(key: String) {
        cancel(key)
        documents.removeValue(forKey: key)
    }

    func transcribe(_ audio: URL, language: TranscriptLanguage, labelDualTrackSpeakers: Bool = true) throws {
        guard #available(macOS 26.0, *) else { throw RecordingError("本机转写需要 macOS 26 或更高版本。") }
        let key = try TranscriptStore.key(for: audio)
        switch documents[key] {
        case .preparing, .transcribing: return
        default: break
        }
        documents[key] = .preparing
        queued.append((key, audio, language, labelDualTrackSpeakers))
        startFileTask()
    }

    func cancel(_ key: String) {
        queued.removeAll { $0.key == key }
        if activeFileKey == key {
            fileTask?.cancel()
            fileTask = nil
            activeFileKey = nil
            documents.removeValue(forKey: key)
            startFileTask()
            return
        }
        if case .preparing = documents[key] {
            documents.removeValue(forKey: key)
        } else if case .transcribing = documents[key] {
            documents.removeValue(forKey: key)
        }
    }

    func cancelAll() {
        let pendingKeys = queued.map(\.key) + (activeFileKey.map { [$0] } ?? [])
        queued.removeAll()
        fileTask?.cancel()
        fileTask = nil
        activeFileKey = nil
        for key in pendingKeys {
            switch documents[key] {
            case .preparing, .transcribing:
                documents.removeValue(forKey: key)
            default:
                break
            }
        }
    }

    private func startFileTask() {
        guard #available(macOS 26.0, *), fileTask == nil, !queued.isEmpty else { return }
        let job = queued.removeFirst()
        activeFileKey = job.key
        fileTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let document: TranscriptDocument
                if job.labelDualTrackSpeakers, let stems = StemStore.load(job.key) {
                    document = try await Self.transcribeDualTrackStems(
                        stems: stems,
                        language: job.language
                    ) { [weak self] in
                        await self?.markFileReady(job.key)
                    }
                } else {
                    let raw = try await NativeTranscription.run(input: .file(job.url), language: job.language) { [weak self] in
                        await self?.markFileReady(job.key)
                    } update: { _ in }
                    if job.labelDualTrackSpeakers, let profile = SpeakerProfileStore.load(job.key) {
                        document = TranscriptDocument(language: raw.language, cues: profile.attribute(cues: raw.cues))
                    } else {
                        document = raw
                    }
                }
                try Task.checkCancellation()
                guard !document.cues.isEmpty else { throw RecordingError("没有识别到可转写的语音。请确认音量和语言。") }
                try TranscriptStore.save(document, for: job.key)
                await self?.finishFile(.ready(document), key: job.key)
            } catch is CancellationError {
                await self?.finishCancelled(key: job.key)
            } catch {
                if Task.isCancelled {
                    await self?.finishCancelled(key: job.key)
                } else {
                    await self?.finishFile(.failed(error.localizedDescription), key: job.key)
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private static func transcribeDualTrackStems(
        stems: RecordingStems,
        language: TranscriptLanguage,
        ready: @escaping @Sendable () async -> Void
    ) async throws -> TranscriptDocument {
        var mergedCues: [TranscriptCue] = []
        var firstError: Error?

        do {
            let sysDoc = try await NativeTranscription.run(input: .file(stems.systemURL), language: language) {
                await ready()
            } update: { _ in }
            mergedCues.append(contentsOf: sysDoc.cues.map {
                TranscriptCue(start: $0.start, end: $0.end, text: $0.text, speaker: .other)
            })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            firstError = error
        }

        try Task.checkCancellation()

        do {
            let micDoc = try await NativeTranscription.run(input: .file(stems.microphoneURL), language: language) {
                await ready()
            } update: { _ in }
            mergedCues.append(contentsOf: micDoc.cues.map {
                TranscriptCue(start: $0.start, end: $0.end, text: $0.text, speaker: .me)
            })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if mergedCues.isEmpty { throw firstError ?? error }
        }

        if mergedCues.isEmpty, let firstError {
            throw firstError
        }

        let sorted = mergedCues.sorted { lhs, rhs in
            if abs(lhs.start - rhs.start) > 0.001 { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        return TranscriptDocument(language: language.rawValue, cues: sorted)
    }

    private func markFileReady(_ key: String) {
        guard activeFileKey == key else { return }
        documents[key] = .transcribing
    }

    private func finishFile(_ state: State, key: String) {
        guard activeFileKey == key else { return }
        documents[key] = state
        fileTask = nil
        activeFileKey = nil
        startFileTask()
    }

    private func finishCancelled(key: String) {
        guard activeFileKey == key else { return }
        documents.removeValue(forKey: key)
        fileTask = nil
        activeFileKey = nil
        startFileTask()
    }

    private func markLiveReady(_ operation: UUID) {
        guard liveOperation == operation else { return }
        liveStatus = "正在转写"
    }

    private func receiveLive(_ update: LiveTranscriptUpdate, operation: UUID) {
        guard liveOperation == operation else { return }
        if update.isFinal {
            partialTranslateDebounce?.cancel()
            partialTranslateDebounce = nil
            if !update.text.isEmpty {
                let entryID = UUID()
                liveEntries.append(LiveTranscriptEntry(id: entryID, text: update.text, translatedText: nil))
                let fallbackNow = liveElapsedSeconds()
                let cueStart = update.start ?? max(liveCues.last?.cue.end ?? 0, max(0, fallbackNow - 2))
                let cueEnd = update.end ?? max(cueStart + 0.5, fallbackNow)
                let cue = TranscriptCue(start: cueStart, end: max(cueStart + 0.001, cueEnd), text: update.text)
                liveCues.append((entryID: entryID, cue: cue))
                liveTranslationContinuation?.yield(LiveTranslationJob(entryID: entryID, text: update.text, isPartial: false))
            }
            if liveEntries.count > 24 { liveEntries.removeFirst(liveEntries.count - 24) }
            partialLine = ""
            partialTranslatedLine = ""
        } else {
            partialLine = update.text
            if update.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                partialTranslatedLine = ""
            } else if let continuation = liveTranslationContinuation {
                let textSnapshot = update.text
                partialTranslateDebounce?.cancel()
                partialTranslateDebounce = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled, self?.partialLine == textSnapshot else { return }
                    continuation.yield(LiveTranslationJob(entryID: nil, text: textSnapshot, isPartial: true))
                }
            }
        }
    }

    private func failLive(_ message: String, operation: UUID) {
        guard liveOperation == operation else { return }
        liveStatus = "实时转写暂不可用。\(message)"
    }

    private func liveElapsedSeconds() -> Double {
        guard let liveStartedAt else { return 0 }
        let components = liveStartedAt.duration(to: .now).components
        return max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
    }
}
