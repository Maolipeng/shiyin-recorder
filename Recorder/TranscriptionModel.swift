import Foundation
import Observation

@MainActor @Observable
final class TranscriptionModel {
    enum State {
        case preparing, transcribing, ready(TranscriptDocument), failed(String)
    }

    struct LiveSummary: Sendable {
        let language: TranscriptLanguage
        let cues: [TranscriptCue]
    }

    var liveEnabled = false
    var language = TranscriptLanguage.mandarin
    private(set) var liveStatus = ""
    private(set) var liveLines: [String] = []
    private(set) var partialLine = ""
    private(set) var documents: [String: State] = [:]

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
    @ObservationIgnored private var liveCues: [TranscriptCue] = []
    @ObservationIgnored private var recordingLanguage: TranscriptLanguage?
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var activeFileKey: String?
    @ObservationIgnored private var queued: [(key: String, url: URL, language: TranscriptLanguage)] = []

    func beginLive(_ feed: LiveAudioFeed, language: TranscriptLanguage) {
        guard #available(macOS 26.0, *) else { return }
        liveTask?.cancel()
        let operation = UUID()
        liveOperation = operation
        liveStartedAt = .now
        liveCues = []
        recordingLanguage = language
        liveStatus = "正在准备系统语音模型…"
        liveLines = []
        partialLine = ""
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
        var collected = liveCues
        let trailing = partialLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            let nowElapsed = liveElapsedSeconds()
            let start = max(collected.last?.end ?? 0, max(0, nowElapsed - 2))
            let end = max(start + 0.5, nowElapsed)
            collected.append(TranscriptCue(start: start, end: end, text: trailing))
        }
        recordingLanguage = nil
        liveOperation = nil
        liveStartedAt = nil
        liveCues = []
        partialLine = ""
        liveTask?.cancel()
        liveTask = nil
        return LiveSummary(language: previous, cues: collected)
    }

    func storeLiveTranscript(_ cues: [TranscriptCue], language: TranscriptLanguage, for audio: URL) throws {
        let key = try TranscriptStore.key(for: audio)
        let document = TranscriptDocument(language: language.rawValue, cues: cues.sorted { $0.start < $1.start })
        try TranscriptStore.save(document, for: key)
        documents[key] = .ready(document)
    }

    func load(_ key: String) {
        guard documents[key] == nil, let saved = TranscriptStore.load(key) else { return }
        documents[key] = .ready(saved)
    }

    func removeCached(key: String) {
        cancel(key)
        documents.removeValue(forKey: key)
    }

    func transcribe(_ audio: URL, language: TranscriptLanguage) throws {
        guard #available(macOS 26.0, *) else { throw RecordingError("本机转写需要 macOS 26 或更高版本。") }
        let key = try TranscriptStore.key(for: audio)
        switch documents[key] {
        case .preparing, .transcribing: return
        default: break
        }
        documents[key] = .preparing
        queued.append((key, audio, language))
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
                let document = try await NativeTranscription.run(input: .file(job.url), language: job.language) { [weak self] in
                    await self?.markFileReady(job.key)
                } update: { _ in }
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
            if !update.text.isEmpty {
                liveLines.append(update.text)
                let fallbackNow = liveElapsedSeconds()
                let cueStart = update.start ?? max(liveCues.last?.end ?? 0, max(0, fallbackNow - 2))
                let cueEnd = update.end ?? max(cueStart + 0.5, fallbackNow)
                liveCues.append(TranscriptCue(start: cueStart, end: max(cueStart + 0.001, cueEnd), text: update.text))
            }
            if liveLines.count > 24 { liveLines.removeFirst(liveLines.count - 24) }
            partialLine = ""
        } else {
            partialLine = update.text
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
