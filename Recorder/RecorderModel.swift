import AppKit
import AVFoundation
import Observation

@MainActor @Observable
final class RecorderModel {
    enum SourceMode: String, CaseIterable {
        case system, application

        var title: String { self == .system ? "系统声音" : "指定应用" }
    }

    enum CaptureMode: String, CaseIterable, Sendable {
        case internalOnly, mixed, microphoneOnly

        var title: String {
            switch self {
            case .internalOnly: "纯内录"
            case .mixed: "混合录音"
            case .microphoneOnly: "纯外录"
            }
        }

        var shortTitle: String {
            switch self {
            case .internalOnly: "内录"
            case .mixed: "混合"
            case .microphoneOnly: "麦克风"
            }
        }

        var includesInternal: Bool { self != .microphoneOnly }
        var includesMicrophone: Bool { self != .internalOnly }
    }

    enum Phase: Equatable {
        case ready, waiting, starting, recording, paused, saving
    }

    struct Notice {
        let message: String
        let isWarning: Bool
    }

    struct Recording: Identifiable, Equatable {
        var id: URL { url }
        let url: URL
        let title: String
        let date: Date
        let category: URL?
    }

    enum LibraryFilter: Hashable {
        case all, uncategorized, category(URL)
    }

    struct TranscriptSearchHit: Identifiable, Equatable {
        var id: String { cue.id }
        let cue: TranscriptCue
    }

    struct SearchMatch: Identifiable {
        var id: URL { recording.id }
        let recording: Recording
        let transcriptHits: [TranscriptSearchHit]
        let bookmarkHits: [RecordingBookmark]
    }

    static let waveBarCount = 37
    static let supportedPlaybackRates: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var mode = SourceMode.system
    var playingOnly = false {
        didSet { refreshSources() }
    }
    var captureMode = CaptureMode.internalOnly
    var selectedSourceID: String?
    var selectedMicrophoneUID: String?
    var libraryFilter = LibraryFilter.all
    var isMiniMode = false
    var isMiniAlwaysOnTop = true
    var showMiniTranscript = false
    private(set) var phase = Phase.ready
    private(set) var sources: [AudioSource] = []
    private(set) var inputDevices: [AudioInputDevice] = []
    private(set) var recordings: [Recording] = []
    private(set) var categories: [URL] = []
    private(set) var durations: [URL: TimeInterval] = [:]
    private(set) var transcriptAvailable: Set<URL> = []
    private(set) var stemsAvailable: Set<URL> = []
    private(set) var transcriptDocuments: [URL: TranscriptDocument] = [:]
    private(set) var bookmarksByURL: [URL: [RecordingBookmark]] = [:]
    private(set) var liveBookmarks: [RecordingBookmark] = []
    private(set) var isImporting = false
    private(set) var importStatusText = ""
    private(set) var defaultMicrophoneName = "系统默认输入"
    private(set) var notice: Notice?
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Float = 0
    private(set) var microphoneLevel: Float = 0
    private(set) var waveBars: [Float] = Array(repeating: 0.08, count: RecorderModel.waveBarCount)
    private(set) var quiet = false
    private(set) var microphoneQuiet = false

    // Inline playback state
    private(set) var previewURL: URL?
    private(set) var isPlayingPreview = false
    private(set) var playbackTime: TimeInterval = 0
    private(set) var playbackDuration: TimeInterval = 0
    private(set) var playbackPeaks: [Float] = []
    private(set) var playbackRate: Double = 1.0

    @ObservationIgnored private var capture: AudioCapture?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var waveformTask: Task<Void, Never>?
    @ObservationIgnored private var activeTicker: Task<Void, Never>?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    @ObservationIgnored private var accumulatedElapsed: TimeInterval = 0
    @ObservationIgnored private var lastSignalAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastMicrophoneSignalAt: ContinuousClock.Instant?
    @ObservationIgnored private var nextSourceCheck: ContinuousClock.Instant?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var wavePhase: Double = 0

    let folder: URL = {
        AppStorage.migrateLegacyDirectoriesIfNeeded()
        return AppStorage.recordingsFolder
    }()
    let settings = RecordingSettings()
    let transcription = TranscriptionModel()

    init() {
        transcription.language = settings.defaultLanguage
    }

    var selectedSource: AudioSource? { sources.first { $0.id == selectedSourceID } }
    var selectedMicrophone: AudioInputDevice? { inputDevices.first { $0.uid == selectedMicrophoneUID } }
    var activeMicrophoneName: String { selectedMicrophone?.name ?? defaultMicrophoneName }
    var previewRecording: Recording? { recordings.first { $0.url == previewURL } }

    var visibleRecordings: [Recording] {
        switch libraryFilter {
        case .all: recordings
        case .uncategorized: recordings.filter { $0.category == nil }
        case let .category(url): recordings.filter { $0.category == url }
        }
    }

    var isCapturing: Bool { phase == .recording || phase == .paused }
    var canTogglePause: Bool { phase == .recording || phase == .paused }

    var canToggle: Bool {
        phase == .recording || phase == .paused || phase == .waiting || (phase == .ready &&
            (!captureMode.includesInternal || mode == .system || selectedSource != nil))
    }

    func toggleMiniMode() {
        isMiniMode.toggle()
    }

    func toggleMiniPin() {
        isMiniAlwaysOnTop.toggle()
    }

    func toggleMiniTranscript() {
        showMiniTranscript.toggle()
    }

    var activeRouteSummary: String {
        let internalName = mode == .system ? "系统全部声音" : (selectedSource?.name ?? "未选择应用")
        switch captureMode {
        case .internalOnly: return internalName
        case .mixed: return "\(internalName) + \(activeMicrophoneName)"
        case .microphoneOnly: return activeMicrophoneName
        }
    }

    func count(for filter: LibraryFilter) -> Int {
        switch filter {
        case .all: recordings.count
        case .uncategorized: recordings.count { $0.category == nil }
        case let .category(url): recordings.count { $0.category == url }
        }
    }

    var playbackRateLabel: String {
        Self.formatPlaybackRate(playbackRate)
    }

    static func formatPlaybackRate(_ rate: Double) -> String {
        let rounded = (rate * 100).rounded() / 100
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))x"
        }
        if (rounded * 10).truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.1fx", rounded)
        }
        return String(format: "%.2fx", rounded)
    }

    func setPlaybackRate(_ rate: Double) {
        let clamped = min(2.0, max(0.5, rate))
        playbackRate = clamped
        if let player {
            player.enableRate = true
            player.rate = Float(clamped)
        }
    }

    func cyclePlaybackRate() {
        let rates = Self.supportedPlaybackRates
        if let idx = rates.firstIndex(where: { abs($0 - playbackRate) < 0.01 }) {
            setPlaybackRate(rates[(idx + 1) % rates.count])
        } else {
            setPlaybackRate(1.0)
        }
    }

    func bookmarks(for recording: Recording) -> [RecordingBookmark] {
        bookmarksByURL[recording.url] ?? []
    }

    func addLiveBookmark(note: String = "") {
        guard isCapturing else { return }
        let mark = RecordingBookmark(time: elapsed, note: note)
        liveBookmarks.append(mark)
        let suffix = mark.note.isEmpty ? "" : " · \(mark.note)"
        report("已标记重点 \(mark.timestamp)\(suffix)", warning: false)
    }

    func updateLiveBookmark(_ id: UUID, note: String) {
        guard let idx = liveBookmarks.firstIndex(where: { $0.id == id }) else { return }
        liveBookmarks[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func removeLiveBookmark(_ id: UUID) {
        liveBookmarks.removeAll { $0.id == id }
    }

    func addBookmark(to recording: Recording, at time: TimeInterval, note: String = "") {
        var list = bookmarksByURL[recording.url] ?? []
        let mark = RecordingBookmark(time: time, note: note)
        list.append(mark)
        list.sort { $0.time < $1.time }
        persistBookmarks(list, for: recording)
        report("已添加重点标记 \(mark.timestamp)", warning: false)
    }

    func updateBookmark(_ id: UUID, for recording: Recording, note: String) {
        var list = bookmarksByURL[recording.url] ?? []
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        persistBookmarks(list, for: recording)
    }

    func removeBookmark(_ id: UUID, for recording: Recording) {
        var list = bookmarksByURL[recording.url] ?? []
        list.removeAll { $0.id == id }
        persistBookmarks(list, for: recording)
    }

    private func persistBookmarks(_ list: [RecordingBookmark], for recording: Recording) {
        bookmarksByURL[recording.url] = list
        do {
            let key = try TranscriptStore.key(for: recording.url)
            try BookmarkStore.save(list, for: key)
        } catch {
            report("无法保存重点标记。\(error.localizedDescription)", warning: true)
        }
    }

    func searchMatches(query: String) -> [SearchMatch] {
        Self.searchRecordings(visibleRecordings, query: query, transcripts: transcriptDocuments, bookmarks: bookmarksByURL)
    }

    static func searchRecordings(
        _ recordings: [Recording],
        query: String,
        transcripts: [URL: TranscriptDocument],
        bookmarks: [URL: [RecordingBookmark]]
    ) -> [SearchMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            return recordings.map { SearchMatch(recording: $0, transcriptHits: [], bookmarkHits: []) }
        }
        return recordings.compactMap { recording in
            let titleHit = recording.title.localizedStandardContains(term)
            let categoryHit = recording.category?.lastPathComponent.localizedStandardContains(term) == true
            let matchedBookmarks = (bookmarks[recording.url] ?? []).filter {
                !$0.note.isEmpty && $0.note.localizedStandardContains(term)
            }
            let matchedCues = (transcripts[recording.url]?.cues ?? [])
                .filter {
                    $0.text.localizedStandardContains(term)
                        || ($0.translatedText?.localizedStandardContains(term) == true)
                        || ($0.speaker?.label.localizedStandardContains(term) == true)
                }
                .prefix(2)
                .map { TranscriptSearchHit(cue: $0) }
            guard titleHit || categoryHit || !matchedBookmarks.isEmpty || !matchedCues.isEmpty else {
                return nil
            }
            return SearchMatch(recording: recording, transcriptHits: matchedCues, bookmarkHits: matchedBookmarks)
        }
    }

    func hasTranscript(for recording: Recording) -> Bool {
        if transcriptAvailable.contains(recording.url) { return true }
        if let key = try? TranscriptStore.key(for: recording.url),
           case .ready = transcription.documents[key] {
            return true
        }
        return false
    }

    func hasStems(for recording: Recording) -> Bool {
        stemsAvailable.contains(recording.url)
    }

    func revealStems(for recording: Recording) {
        guard let key = try? TranscriptStore.key(for: recording.url),
              let stems = StemStore.load(key) else {
            report("未找到这份录音的独立分轨文件。", warning: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([stems.systemURL, stems.microphoneURL])
    }

    func exportStems(for recording: Recording) {
        guard let key = try? TranscriptStore.key(for: recording.url),
              let stems = StemStore.load(key) else {
            report("未找到这份录音的独立分轨文件。", warning: true)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导出独立分轨"
        panel.message = "选择保存「\(recording.title)」系统内录与麦克风分轨的文件夹。"
        panel.prompt = "导出到这里"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = recording.url.deletingLastPathComponent()
        panel.begin { [weak self] response in
            guard response == .OK, let destinationFolder = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let exported = try StemStore.export(stems, title: recording.title, to: destinationFolder)
                    NSWorkspace.shared.activateFileViewerSelecting([exported.system, exported.microphone])
                    self.report("已导出系统内录与麦克风分轨。", warning: false)
                } catch {
                    self.report("导出分轨失败。\(error.localizedDescription)", warning: true)
                }
            }
        }
    }

    func refreshMicrophoneName() {
        defaultMicrophoneName = CoreAudioProperties.defaultInputDeviceName() ?? "系统默认输入"
        let available = CoreAudioProperties.inputDevices()
        if available != inputDevices { inputDevices = available }
        if let selectedMicrophoneUID, !available.contains(where: { $0.uid == selectedMicrophoneUID }) {
            self.selectedMicrophoneUID = nil
        }
    }

    func refreshSources() {
        refreshMicrophoneName()
        guard phase == .ready else { return }
        do {
            let available = try AudioSources.current(playingOnly: playingOnly)
            if available != sources { sources = available }
            if selectedSource == nil { selectedSourceID = nil }
        } catch {
            sources = []
            selectedSourceID = nil
            report(error.localizedDescription, warning: true)
        }
    }

    func refreshRecordings() {
        refreshMicrophoneName()
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey,
                                         .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        do {
            let manager = FileManager.default
            let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            categories = files.filter { url in
                guard let values = try? url.resourceValues(forKeys: keys) else { return false }
                return values.isDirectory == true && values.isSymbolicLink != true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if case let .category(url) = libraryFilter, !categories.contains(url) { libraryFilter = .all }

            var library = files.compactMap { readRecording($0, category: nil, keys: keys) }
            for category in categories {
                do {
                    let children = try manager.contentsOfDirectory(at: category, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
                    library.append(contentsOf: children.compactMap { readRecording($0, category: category, keys: keys) })
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    continue
                } catch {
                    report("无法读取「\(category.lastPathComponent)」。\(error.localizedDescription)", warning: true)
                }
            }
            recordings = library.sorted { $0.date > $1.date }
            let validURLs = Set(recordings.map(\.url))
            durations = durations.filter { validURLs.contains($0.key) }
            transcriptAvailable = transcriptAvailable.intersection(validURLs)
            stemsAvailable = stemsAvailable.intersection(validURLs)
            transcriptDocuments = transcriptDocuments.filter { validURLs.contains($0.key) }
            bookmarksByURL = bookmarksByURL.filter { validURLs.contains($0.key) }
            if let previewURL, !validURLs.contains(previewURL) { stopPreview() }
            loadRecordingMetadata(for: recordings.map(\.url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            categories = []
            recordings = []
            durations = [:]
            transcriptAvailable = []
            stemsAvailable = []
            transcriptDocuments = [:]
            bookmarksByURL = [:]
            libraryFilter = .all
            stopPreview()
        } catch {
            report("无法读取录音文件夹。\(error.localizedDescription)", warning: true)
        }
    }

    func refreshTranscriptBadges() {
        loadRecordingMetadata(for: recordings.map(\.url))
    }

    private func loadRecordingMetadata(for urls: [URL]) {
        metadataTask?.cancel()
        let existingDurations = durations
        metadataTask = Task.detached(priority: .utility) { [weak self] in
            var computedDurations: [URL: TimeInterval] = [:]
            var withTranscript: Set<URL> = []
            var withStems: Set<URL> = []
            var loadedTranscripts: [URL: TranscriptDocument] = [:]
            var loadedBookmarks: [URL: [RecordingBookmark]] = [:]
            for url in urls {
                if Task.isCancelled { return }
                if let cached = existingDurations[url] {
                    computedDurations[url] = cached
                } else if let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 {
                    computedDurations[url] = Double(file.length) / file.processingFormat.sampleRate
                }
                if let key = try? TranscriptStore.key(for: url) {
                    if let doc = TranscriptStore.load(key) {
                        withTranscript.insert(url)
                        loadedTranscripts[url] = doc
                    }
                    if StemStore.exists(key) {
                        withStems.insert(url)
                    }
                    let marks = BookmarkStore.load(key)
                    if !marks.isEmpty {
                        loadedBookmarks[url] = marks
                    }
                }
            }
            if Task.isCancelled { return }
            let finalDurations = computedDurations
            let finalTranscripts = withTranscript
            let finalStems = withStems
            let finalDocs = loadedTranscripts
            let finalBookmarks = loadedBookmarks
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.durations.merge(finalDurations) { _, latest in latest }
                self.transcriptAvailable = finalTranscripts
                self.stemsAvailable = finalStems
                self.transcriptDocuments = finalDocs
                self.bookmarksByURL = finalBookmarks
            }
        }
    }

    private func readRecording(_ url: URL, category: URL?, keys: Set<URLResourceKey>) -> Recording? {
        guard url.pathExtension.lowercased() == "m4a",
              let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        let filename = url.deletingPathExtension().lastPathComponent
        let title = Self.parseRecordingTitle(from: filename)
        return Recording(url: url, title: title, date: values.creationDate ?? values.contentModificationDate ?? .distantPast,
                         category: category)
    }

    static func parseRecordingTitle(from filename: String) -> String {
        let parts = filename.components(separatedBy: " · ")
        return parts.count >= 3 ? parts.dropFirst().dropLast().joined(separator: " · ") : filename
    }

    func toggleRecording() {
        switch phase {
        case .ready: start()
        case .waiting:
            phase = .ready
            nextSourceCheck = nil
            refreshSources()
        case .recording, .paused: stop()
        case .starting, .saving: break
        }
    }

    func togglePause() {
        guard let capture else { return }
        switch phase {
        case .recording:
            if let startedAt {
                accumulatedElapsed += Self.seconds(from: startedAt, to: .now)
            }
            startedAt = nil
            elapsed = accumulatedElapsed
            capture.setPaused(true)
            level = 0
            microphoneLevel = 0
            quiet = false
            microphoneQuiet = false
            phase = .paused
        case .paused:
            let now = ContinuousClock.now
            capture.setPaused(false)
            startedAt = now
            lastSignalAt = now
            lastMicrophoneSignalAt = now
            phase = .recording
        default:
            break
        }
    }

    static func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> TimeInterval {
        let passed = start.duration(to: end).components
        return max(0, Double(passed.seconds) + Double(passed.attoseconds) / 1e18)
    }

    func tick() {
        if let player, previewURL != nil {
            if isPlayingPreview {
                if player.isPlaying {
                    playbackTime = min(playbackDuration, max(0, player.currentTime))
                } else {
                    isPlayingPreview = false
                    playbackTime = 0
                    player.currentTime = 0
                }
            }
        }
        if phase == .waiting { checkWaitingSource() }
        if phase == .paused {
            decayWaveBars()
            if let capture {
                let metrics = capture.metrics()
                let microphone = capture.microphoneMetrics()
                if metrics.writeError != noErr || (microphone?.writeError ?? noErr) != noErr || microphone?.deviceDisconnected == true {
                    stop()
                }
            }
            return
        }
        guard phase == .recording, let capture, let startedAt else {
            decayWaveBars()
            return
        }
        let now = ContinuousClock.now
        elapsed = accumulatedElapsed + Self.seconds(from: startedAt, to: now)
        let metrics = capture.metrics()
        let microphone = capture.microphoneMetrics()
        level = meterLevel(metrics.peak, previous: level)
        microphoneLevel = meterLevel(microphone?.peak ?? 0, previous: microphoneLevel)
        updateLiveWaveBars(energy: max(level, microphoneLevel))
        if metrics.peak > 0.001 { lastSignalAt = now }
        if let microphone, microphone.peak > 0.001 { lastMicrophoneSignalAt = now }
        quiet = captureMode.includesInternal && (lastSignalAt ?? startedAt).duration(to: now) > .seconds(6)
        microphoneQuiet = captureMode.includesMicrophone && (lastMicrophoneSignalAt ?? startedAt).duration(to: now) > .seconds(6)
        if metrics.writeError != noErr || (microphone?.writeError ?? noErr) != noErr || microphone?.deviceDisconnected == true { stop() }
    }

    private func updateLiveWaveBars(energy: Float) {
        wavePhase += 0.34
        let count = Self.waveBarCount
        let mid = Double(count - 1) / 2.0
        var updated = waveBars
        let boosted = min(1.0, max(0.08, Double(energy) * 1.12))
        for index in 0..<count {
            let dist = abs(Double(index) - mid) / mid
            let bell = exp(-dist * dist * 2.4)
            let harmonic = 0.56 + 0.44 * abs(sin(wavePhase * 1.15 + Double(index) * 0.55) * cos(wavePhase * 0.62 - Double(index) * 0.31))
            let target = Float(min(1.0, max(0.08, bell * (0.14 + boosted * 0.92 * harmonic))))
            updated[index] = updated[index] * 0.48 + target * 0.52
        }
        waveBars = updated
    }

    private func decayWaveBars() {
        guard waveBars.contains(where: { $0 > 0.09 }) else { return }
        waveBars = waveBars.map { max(0.08, $0 * 0.80) }
    }

    private func meterLevel(_ peak: Float, previous: Float) -> Float {
        let scaled = (20 * log10(max(peak, 0.001)) + 54) / 54
        return max(max(0, min(1, scaled)), previous * 0.71)
    }

    func showFolder() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(folder) { report("无法在 Finder 打开录音文件夹。", warning: true) }
        } catch {
            report(error.localizedDescription, warning: true)
        }
    }

    func openImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "导入音视频文件"
        panel.message = "选择音频或视频文件（支持 M4A / MP3 / WAV / FLAC / MP4 / MOV），将提取音轨加入资料库。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = MediaImport.supportedContentTypes
        panel.begin { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.importMedia(urls: panel.urls)
            }
        }
    }

    func importMedia(urls: [URL]) {
        guard !isImporting else {
            report("正在导入其他文件，请稍候。", warning: true)
            return
        }
        var seen: Set<URL> = []
        let candidates = urls
            .map(\.standardizedFileURL)
            .filter { MediaImport.isSupported(url: $0) && seen.insert($0).inserted }

        guard !candidates.isEmpty else {
            report("未检测到支持的音视频格式（支持 M4A / MP3 / WAV / FLAC / MP4 / MOV）。", warning: true)
            return
        }

        let targetCategory: URL? = {
            if case let .category(url) = libraryFilter { return url }
            return nil
        }()

        let jobs: [(source: URL, destination: URL, title: String)] = candidates.map { source in
            let title = source.deletingPathExtension().lastPathComponent
            let dest = recordingURL(title: title, in: targetCategory)
            return (source, dest, title)
        }

        isImporting = true
        importStatusText = jobs.count == 1 ? "正在导入…" : "正在导入 0/\(jobs.count)…"
        notice = nil

        Task {
            var importedCount = 0
            var firstError: String?
            for (index, job) in jobs.enumerated() {
                importStatusText = jobs.count == 1
                    ? "正在导入「\(job.title)」…"
                    : "正在导入 \(index + 1)/\(jobs.count)…"
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try await MediaImport.importFile(from: job.source, to: job.destination)
                    }.value
                    importedCount += 1
                } catch {
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            isImporting = false
            importStatusText = ""
            refreshRecordings()

            if importedCount == jobs.count {
                let message = importedCount == 1
                    ? "已导入「\(jobs[0].title)」，可回听、裁剪或转写。"
                    : "已导入 \(importedCount) 份音视频文件。"
                report(message, warning: false)
            } else if importedCount > 0 {
                report("已导入 \(importedCount)/\(jobs.count) 份文件。\(firstError ?? "")", warning: true)
            } else {
                report("导入失败。\(firstError ?? "请确认文件未损坏且包含音轨。")", warning: true)
            }
        }
    }

    func play(_ recording: Recording) {
        guard phase == .ready else { return }
        if previewURL == recording.url, player != nil {
            togglePlaybackPause()
            return
        }
        loadAndPlay(recording, startAt: 0)
    }

    func play(_ recording: Recording, at time: TimeInterval) {
        guard phase == .ready else { return }
        if previewURL == recording.url, player != nil {
            seekPlayback(to: time, autoPlay: true)
            return
        }
        loadAndPlay(recording, startAt: time)
    }

    private func ensureActiveTicker() {
        let shouldRun = isCapturing || phase == .waiting || isPlayingPreview
        if shouldRun {
            guard activeTicker == nil else { return }
            activeTicker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard let self, !Task.isCancelled else { break }
                    self.tick()
                    if !(self.isCapturing || self.phase == .waiting || self.isPlayingPreview) {
                        break
                    }
                }
                self?.activeTicker = nil
            }
        } else {
            activeTicker?.cancel()
            activeTicker = nil
        }
    }

    private func loadAndPlay(_ recording: Recording, startAt time: TimeInterval) {
        stopPreview()
        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: recording.url)
            audioPlayer.enableRate = true
            audioPlayer.prepareToPlay()
            audioPlayer.rate = Float(playbackRate)
            let total = audioPlayer.duration.isFinite ? max(0, audioPlayer.duration) : 0
            let clamped = min(max(0, time), max(0, total - 0.05))
            audioPlayer.currentTime = clamped
            guard audioPlayer.play() else { throw RecordingError("无法播放这份录音。") }
            player = audioPlayer
            previewURL = recording.url
            playbackDuration = total
            playbackTime = clamped
            isPlayingPreview = true
            if total > 0 { durations[recording.url] = total }
            loadPlaybackWaveform(for: recording.url)
            ensureActiveTicker()
        } catch {
            report("无法播放录音。\(error.localizedDescription)", warning: true)
            refreshRecordings()
        }
    }

    private func loadPlaybackWaveform(for url: URL) {
        waveformTask?.cancel()
        playbackPeaks = []
        waveformTask = Task.detached(priority: .userInitiated) { [weak self] in
            let peaks = (try? WaveformReader.peaks(for: url)) ?? []
            if Task.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self, self.previewURL == url else { return }
                self.playbackPeaks = peaks
            }
        }
    }

    func togglePlaybackPause() {
        guard let player else { return }
        if isPlayingPreview {
            player.pause()
            playbackTime = player.currentTime
            isPlayingPreview = false
        } else {
            if playbackDuration > 0, player.currentTime >= playbackDuration - 0.05 {
                player.currentTime = 0
                playbackTime = 0
            }
            player.enableRate = true
            player.rate = Float(playbackRate)
            if player.play() {
                isPlayingPreview = true
                ensureActiveTicker()
            }
        }
    }

    func seekPlayback(to time: TimeInterval, autoPlay: Bool = false) {
        guard let player, playbackDuration > 0 else { return }
        let clamped = min(max(0, time), playbackDuration)
        player.currentTime = clamped
        playbackTime = clamped
        if autoPlay && !isPlayingPreview {
            player.enableRate = true
            player.rate = Float(playbackRate)
            if player.play() {
                isPlayingPreview = true
                ensureActiveTicker()
            }
        }
    }

    func skipPlayback(by delta: TimeInterval) {
        seekPlayback(to: playbackTime + delta)
    }

    func trash(_ recording: Recording) {
        guard phase == .ready else { return }
        if previewURL == recording.url { stopPreview() }
        let transcriptKey = try? TranscriptStore.key(for: recording.url)
        do {
            try FileManager.default.trashItem(at: recording.url, resultingItemURL: nil)
            if let transcriptKey {
                TranscriptStore.remove(transcriptKey)
                BookmarkStore.remove(transcriptKey)
                StemStore.remove(transcriptKey)
                SpeakerProfileStore.remove(transcriptKey)
                transcription.removeCached(key: transcriptKey)
            }
            refreshRecordings()
            report("录音已移到废纸篓。", warning: false)
        } catch {
            refreshRecordings()
            report("无法将录音移到废纸篓。\(error.localizedDescription)", warning: true)
        }
    }

    func trimDestination(for recording: Recording) -> URL {
        recordingURL(title: "\(recording.title)（裁剪）", in: recording.category)
    }

    func didSaveTrim() {
        refreshRecordings()
        report("已保存裁剪副本。", warning: false)
    }

    func rename(_ recording: Recording, to text: String) throws {
        let name = try checkedName(text)
        guard name != recording.title else { return }
        let destination = recordingURL(title: name, date: recording.date, in: recording.category)
        try relocate(recording, to: destination)
        report("录音已重命名。", warning: false)
    }

    func move(_ recording: Recording, to category: URL?) {
        do {
            try fileRecording(recording, in: category)
        } catch {
            refreshRecordings()
            report("无法移动录音。\(error.localizedDescription)", warning: true)
        }
    }

    func createCategory(_ text: String, moving recording: Recording?) throws {
        guard phase == .ready else { throw RecordingError("请先停止录音。") }
        let name = try checkedName(text)
        let category = folder.appendingPathComponent(name, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard !manager.fileExists(atPath: category.path) else { throw RecordingError("已有同名分类或文件。") }
        try manager.createDirectory(at: category, withIntermediateDirectories: false)
        refreshRecordings()
        if let recording { try fileRecording(recording, in: category) }
        libraryFilter = .category(category)
    }

    private func fileRecording(_ recording: Recording, in category: URL?) throws {
        guard category != recording.category else { return }
        if let category, !categories.contains(category) { throw RecordingError("该分类已不存在。") }
        let directory = category ?? folder
        let originalName = directory.appendingPathComponent(recording.url.lastPathComponent)
        let destination = FileManager.default.fileExists(atPath: originalName.path)
            ? recordingURL(title: recording.title, date: recording.date, in: category) : originalName
        try relocate(recording, to: destination)
        report("录音已移到「\(category?.lastPathComponent ?? "未分类")」。", warning: false)
    }

    private func relocate(_ recording: Recording, to destination: URL) throws {
        guard phase == .ready else { throw RecordingError("请先停止录音。") }
        if previewURL == recording.url { stopPreview() }
        try FileManager.default.moveItem(at: recording.url, to: destination)
        refreshRecordings()
    }

    private func checkedName(_ text: String) throws -> String {
        try Self.validatedName(text)
    }

    static func validatedName(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        guard !name.isEmpty, !name.hasPrefix("."), name.rangeOfCharacter(from: invalid) == nil,
              name.utf8.count <= 160 else {
            throw RecordingError("请输入有效名称。名称不能以点开头，不能包含斜杠、冒号或换行，长度上限约为 50 个汉字。")
        }
        return name
    }

    func finishBeforeQuit() async {
        await transition?.value
        if phase == .recording || phase == .paused { stop() }
        await transition?.value
    }

    private func start() {
        guard captureMode.includesInternal, mode == .application else { beginCapture(source: nil); return }
        refreshSources()
        guard let source = selectedSource else {
            report(playingOnly ? "请选择一个正在播放声音的应用。" : "请选择一个正在运行的应用。", warning: true)
            return
        }
        if source.objects.isEmpty, !source.canStartBeforePlayback {
            stopPreview()
            notice = nil
            elapsed = 0
            nextSourceCheck = .now
            phase = .waiting
            ensureActiveTicker()
            return
        }
        beginCapture(source: source)
    }

    private func checkWaitingSource() {
        let now = ContinuousClock.now
        guard let nextSourceCheck, now >= nextSourceCheck else { return }
        self.nextSourceCheck = now.advanced(by: .milliseconds(250))
        guard let available = try? AudioSources.current(playingOnly: false) else { return }
        guard let source = available.first(where: { $0.id == selectedSourceID }) else {
            phase = .ready
            self.nextSourceCheck = nil
            refreshSources()
            report("所选应用已退出，请重新选择。", warning: true)
            return
        }
        guard !source.objects.isEmpty else { return }
        self.nextSourceCheck = nil
        beginCapture(source: source)
    }

    private func beginCapture(source: AudioSource?) {
        stopPreview()
        phase = .starting
        notice = nil
        elapsed = 0
        accumulatedElapsed = 0
        liveBookmarks = []
        level = 0
        microphoneLevel = 0
        quiet = false
        microphoneQuiet = false
        lastSignalAt = nil
        lastMicrophoneSignalAt = nil
        let mode = captureMode
        let language = transcription.language
        let chosenMicrophoneUID = selectedMicrophoneUID
        let mixConfiguration = settings.mixConfiguration
        let feed = transcription.liveEnabled ? LiveAudioFeed(system: mode.includesInternal, microphone: mode.includesMicrophone) : nil
        let sourceName = source?.name ?? "系统声音"
        let title = mode.includesInternal ? sourceName + (mode.includesMicrophone ? " + 麦克风" : "") : "麦克风"
        let destination = recordingURL(title: title)
        transition = Task {
            do {
                if mode.includesMicrophone {
                    let status = AVCaptureDevice.authorizationStatus(for: .audio)
                    let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .audio) : status == .authorized
                    guard allowed else {
                        throw RecordingError("请在「系统设置 → 隐私与安全性 → 麦克风」允许拾音，或关闭麦克风开关。")
                    }
                }
                let microphoneDeviceID = chosenMicrophoneUID.flatMap(CoreAudioProperties.inputDeviceID(forUID:))
                let session = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    return try AudioCapture.start(destination: destination, source: source,
                                                  includesInternal: mode.includesInternal, includesMicrophone: mode.includesMicrophone,
                                                  microphoneDeviceID: microphoneDeviceID, liveFeed: feed,
                                                  mixConfiguration: mixConfiguration)
                }.value
                capture = session
                startedAt = .now
                phase = .recording
                ensureActiveTicker()
                if let feed { transcription.beginLive(feed, language: language) }
            } catch {
                phase = .ready
                report(error.localizedDescription, warning: true)
            }
            transition = nil
        }
    }

    private func stop() {
        guard let capture else { return }
        let liveSummary = transcription.endLive()
        let pendingBookmarks = liveBookmarks
        liveBookmarks = []
        phase = .saving
        level = 0
        microphoneLevel = 0
        quiet = false
        microphoneQuiet = false
        transition = Task {
            let result = await Task.detached(priority: .userInitiated) { await capture.finish() }.value
            self.capture = nil
            startedAt = nil
            accumulatedElapsed = 0
            phase = .ready
            ensureActiveTicker()
            report(result.message, warning: result.isWarning)
            if let saved = result.savedURL {
                let fileKey = try? TranscriptStore.key(for: saved)
                if let fileKey {
                    if !pendingBookmarks.isEmpty {
                        try? BookmarkStore.save(pendingBookmarks, for: fileKey)
                    }
                    if let stagedStems = result.stagedStems {
                        if (try? StemStore.save(staged: stagedStems, for: fileKey)) == nil {
                            stagedStems.cleanup()
                        }
                    }
                    if let speakerProfile = result.speakerProfile {
                        try? SpeakerProfileStore.save(speakerProfile, for: fileKey)
                    }
                } else {
                    result.stagedStems?.cleanup()
                }
                if let liveSummary {
                    do {
                        if !liveSummary.cues.isEmpty {
                            let finalCues: [TranscriptCue]
                            if settings.autoLabelDualTrackSpeakers, let profile = result.speakerProfile {
                                finalCues = profile.attribute(cues: liveSummary.cues)
                            } else {
                                finalCues = liveSummary.cues
                            }
                            try transcription.storeLiveTranscript(
                                finalCues,
                                language: liveSummary.language,
                                translatedLanguage: liveSummary.translatedLanguage,
                                for: saved
                            )
                        } else {
                            try transcription.transcribe(
                                saved,
                                language: liveSummary.language,
                                labelDualTrackSpeakers: settings.autoLabelDualTrackSpeakers
                            )
                        }
                    } catch {
                        report("录音已保存。\(error.localizedDescription)", warning: true)
                    }
                }
                refreshRecordings()
            } else {
                result.stagedStems?.cleanup()
            }
            transition = nil
        }
    }

    func stopPreview() {
        waveformTask?.cancel()
        waveformTask = nil
        player?.stop()
        player = nil
        previewURL = nil
        isPlayingPreview = false
        playbackTime = 0
        playbackDuration = 0
        playbackPeaks = []
    }

    private func recordingURL(title: String, date: Date = .now, in directory: URL? = nil) -> URL {
        var cleanName = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while cleanName.utf8.count > 180 { cleanName.removeLast() }
        let timestamp = date.formatted(Date.ISO8601FormatStyle(timeZone: .current)
            .year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
            .timeSeparator(.omitted).dateTimeSeparator(.space))
        return (directory ?? folder).appendingPathComponent("\(timestamp) · \(cleanName) · \(UUID().uuidString.prefix(8)).m4a")
    }

    private func report(_ message: String, warning: Bool) {
        notice = Notice(message: message, isWarning: warning)
    }
}
