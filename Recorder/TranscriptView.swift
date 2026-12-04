import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptView: View {
    let recording: RecorderModel.Recording
    let recorder: RecorderModel

    @Environment(\.dismiss) private var dismiss
    @State private var key: String?
    @State private var language = TranscriptLanguage.mandarin
    @State private var searchQuery = ""
    @State private var copiedFeedback: String?
    @State private var error: String?

    private var model: TranscriptionModel { recorder.transcription }
    private var state: TranscriptionModel.State? { key.flatMap { model.documents[$0] } }

    private var busy: Bool {
        switch state {
        case .preparing, .transcribing: true
        default: false
        }
    }

    private var isCurrentRecordingLoaded: Bool {
        recorder.previewURL == recording.url
    }

    private var recordingBookmarks: [RecordingBookmark] {
        recorder.bookmarks(for: recording)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header + Search + Copy
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("录音转写")
                        .font(.system(size: 18, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(recording.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if case let .ready(document) = state {
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("搜索文稿…", text: $searchQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                            if !searchQuery.isEmpty {
                                Button { searchQuery = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 148, height: 28)
                        .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
                        )

                        Button {
                            copyText(document.plainText, feedback: "已复制全文")
                        } label: {
                            Label(copiedFeedback == "已复制全文" ? "已复制" : "复制全文",
                                  systemImage: copiedFeedback == "已复制全文" ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        HStack(spacing: 4) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 11, weight: .medium))
                            Text("拖给 AI")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
                        )
                        .onDrag {
                            guard let fileURL = document.writeTemporaryMarkdown(
                                title: recording.title,
                                date: recording.date,
                                bookmarks: recordingBookmarks
                            ) else {
                                return NSItemProvider(object: document.structuredMarkdown(
                                    title: recording.title,
                                    date: recording.date,
                                    bookmarks: recordingBookmarks
                                ) as NSString)
                            }
                            return NSItemProvider(contentsOf: fileURL) ?? NSItemProvider(object: fileURL as NSURL)
                        }
                        .help("按住拖动此 .md 文稿文件到 ChatGPT / Gemini / Claude 窗口作为附件")
                        .accessibilityLabel("拖拽 Markdown 文稿给 AI")
                    }
                }
            }

            // Bookmark jump strip when recording has bookmarks
            if !recordingBookmarks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(recordingBookmarks) { mark in
                            Button {
                                recorder.play(recording, at: mark.time)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "flag.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(RecorderStyle.warn)
                                    Text(mark.timestamp)
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                    if !mark.note.isEmpty {
                                        Text(mark.note)
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RecorderStyle.pillBackground, in: Capsule())
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(recorder.phase != .ready)
                            .help("跳转到重点标记 \(mark.timestamp)")
                        }
                    }
                }
            }

            // Content Surface
            Group {
                switch state {
                case let .ready(document):
                    transcriptList(document: document)
                case .preparing:
                    pending("正在准备系统语音模型…")
                case .transcribing:
                    pending("正在转写整份录音…")
                case let .failed(message):
                    messageBox(message, symbol: "exclamationmark.triangle")
                case nil:
                    messageBox("选择录音语言后开始转写。首次使用可能需要下载系统语言模型。", symbol: "text.bubble")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
            )

            // Mini playback sync bar when auditioning from transcript
            if isCurrentRecordingLoaded {
                HStack(spacing: 10) {
                    Button(action: recorder.togglePlaybackPause) {
                        Image(systemName: recorder.isPlayingPreview ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(RecorderStyle.record, in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text(recorder.isPlayingPreview ? "正在同步播放" : "已暂停")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("\(formatShortClock(recorder.playbackTime)) / \(formatShortClock(recorder.playbackDuration))")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Menu {
                        ForEach(RecorderModel.supportedPlaybackRates, id: \.self) { rate in
                            Button {
                                recorder.setPlaybackRate(rate)
                            } label: {
                                if abs(recorder.playbackRate - rate) < 0.01 {
                                    Label(RecorderModel.formatPlaybackRate(rate), systemImage: "checkmark")
                                } else {
                                    Text(RecorderModel.formatPlaybackRate(rate))
                                }
                            }
                        }
                    } label: {
                        Text(recorder.playbackRateLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(RecorderStyle.pillBackground, in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                    Button("停止回听") { recorder.stopPreview() }
                        .font(.system(size: 11.5))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(RecorderStyle.rowSelected, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            if let copiedFeedback {
                Label(copiedFeedback, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(RecorderStyle.ok)
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(RecorderStyle.warn)
            }

            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            // Footer controls
            HStack(spacing: 8) {
                Picker("录音语言", selection: $language) {
                    ForEach(TranscriptLanguage.allCases, id: \.self) { item in
                        Text(item.label).tag(item)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(busy)

                if busy, let key {
                    Button("取消转写") {
                        model.cancel(key)
                    }
                } else {
                    Button(state == nil ? "开始转写" : "重新转写", action: begin)
                        .disabled(busy || key == nil)
                }

                if case .ready = state {
                    Text("点击时间码跳转回听")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 4)
                }

                Spacer()

                if case let .ready(document) = state {
                    Menu("发给 AI", systemImage: "sparkles") {
                        Section("复制到剪贴板") {
                            ForEach(AIPromptTemplate.allCases, id: \.self) { template in
                                Button(template.title) {
                                    let payload = document.aiPayload(
                                        template: template,
                                        title: recording.title,
                                        date: recording.date,
                                        bookmarks: recordingBookmarks
                                    )
                                    copyText(payload, feedback: "已复制\(template.shortLabel)，切到 AI 对话直接 ⌘V")
                                }
                            }
                        }

                        Divider()

                        Menu("复制结构化 Markdown 并打开…") {
                            ForEach(AITarget.allCases, id: \.self) { target in
                                Button(target.name) {
                                    sendToAI(document: document, template: .structuredMarkdown, target: target)
                                }
                            }
                        }

                        Menu("复制「会议纪要」提示词并打开…") {
                            ForEach(AITarget.allCases, id: \.self) { target in
                                Button(target.name) {
                                    sendToAI(document: document, template: .meetingMinutes, target: target)
                                }
                            }
                        }

                        Menu("复制「课程笔记」提示词并打开…") {
                            ForEach(AITarget.allCases, id: \.self) { target in
                                Button(target.name) {
                                    sendToAI(document: document, template: .courseNotes, target: target)
                                }
                            }
                        }
                    }
                    .fixedSize()
                    .help("将带重点标记与时间码的文稿复制或直接发给 ChatGPT / Gemini / Claude 等 AI")

                    Menu("导出", systemImage: "square.and.arrow.up") {
                        Button("Markdown（MD · 含时间码与标记）") {
                            export(
                                document.structuredMarkdown(
                                    title: recording.title,
                                    date: recording.date,
                                    bookmarks: recordingBookmarks
                                ),
                                ext: "md"
                            )
                        }
                        Button("纯文本（TXT）") { export(document.plainText, ext: "txt") }
                        Button("字幕（SRT）") { export(document.subtitles, ext: "srt") }
                    }
                    .fixedSize()
                }

                Button("完成") { dismiss() }
                    .recorderProminent()
                    .tint(RecorderStyle.record)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 600, height: 452)
        .onAppear {
            do {
                let identifier = try TranscriptStore.key(for: recording.url)
                model.load(identifier)
                key = identifier
                language = model.language
                if case let .ready(document) = model.documents[identifier],
                   let original = TranscriptLanguage(rawValue: document.language) { language = original }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func transcriptList(document: TranscriptDocument) -> some View {
        let term = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cues = term.isEmpty
            ? document.cues
            : document.cues.filter {
                $0.text.localizedStandardContains(term)
                    || ($0.speaker?.label.localizedStandardContains(term) == true)
            }
        let activeIndex = activeCueIndex(in: cues)

        return Group {
            if cues.isEmpty {
                messageBox("没有匹配「\(term)」的文稿段落。", symbol: "magnifyingglass")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                                let isActive = index == activeIndex
                                HStack(alignment: .firstTextBaseline, spacing: 11) {
                                    Button {
                                        recorder.play(recording, at: cue.start)
                                    } label: {
                                        HStack(spacing: 4) {
                                            if isActive && recorder.isPlayingPreview {
                                                Image(systemName: "speaker.wave.2.fill")
                                                    .font(.system(size: 9))
                                            }
                                            Text(cue.timestamp)
                                                .font(.system(size: 11, weight: .semibold))
                                                .monospacedDigit()
                                        }
                                        .foregroundStyle(isActive ? .white : RecorderStyle.record)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(isActive ? RecorderStyle.record : RecorderStyle.recordSoft,
                                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .help("跳转到 \(cue.timestamp) 试听")
                                    .disabled(recorder.phase != .ready)

                                    if let speaker = cue.speaker {
                                        Text(speaker.label)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(speaker == .me ? RecorderStyle.modeBlue : Color.purple)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                (speaker == .me ? RecorderStyle.modeBlue : Color.purple).opacity(0.12),
                                                in: Capsule()
                                            )
                                    }

                                    Text(cue.text)
                                        .font(.system(size: 13))
                                        .lineSpacing(3)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if let mark = bookmarkNear(cue: cue) {
                                        HStack(spacing: 3) {
                                            Image(systemName: "flag.fill")
                                                .font(.system(size: 9))
                                            if !mark.note.isEmpty {
                                                Text(mark.note)
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .lineLimit(1)
                                            }
                                        }
                                        .foregroundStyle(RecorderStyle.warn)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(RecorderStyle.warn.opacity(0.12), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? RecorderStyle.rowSelected : .clear)
                                )
                                .id(index)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: activeIndex) { _, newIndex in
                        guard let newIndex, recorder.isPlayingPreview, term.isEmpty else { return }
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(newIndex, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func activeCueIndex(in cues: [TranscriptCue]) -> Int? {
        guard isCurrentRecordingLoaded else { return nil }
        return TranscriptDocument.activeCueIndex(in: cues, at: recorder.playbackTime)
    }

    private func bookmarkNear(cue: TranscriptCue) -> RecordingBookmark? {
        recordingBookmarks.first { mark in
            mark.time >= max(0, cue.start - 1.5) && mark.time <= cue.end + 1.5
        }
    }

    private func pending(_ text: String) -> some View {
        VStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func messageBox(_ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title2).accessibilityHidden(true)
            Text(text).font(.callout).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(18)
    }

    private func copyText(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedback = feedback
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if copiedFeedback == feedback { copiedFeedback = nil }
        }
    }

    private func sendToAI(document: TranscriptDocument, template: AIPromptTemplate, target: AITarget) {
        let payload = document.aiPayload(
            template: template,
            title: recording.title,
            date: recording.date,
            bookmarks: recordingBookmarks
        )
        copyText(payload, feedback: "已复制并打开 \(target.name)，直接 ⌘V 粘贴即可")
        target.open()
    }

    private func begin() {
        error = nil
        do {
            try model.transcribe(
                recording.url,
                language: language,
                labelDualTrackSpeakers: recorder.settings.autoLabelDualTrackSpeakers
            )
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func export(_ text: String, ext: String) {
        let panel = NSSavePanel()
        panel.title = "导出转写"
        panel.nameFieldStringValue = "\(recording.title).\(ext)"
        panel.directoryURL = recording.url.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) }
            catch { self.error = "无法导出。\(error.localizedDescription)" }
        }
    }
}

enum AITarget: CaseIterable {
    case chatgpt, gemini, claude, deepseek, kimi

    var name: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .gemini: "Gemini"
        case .claude: "Claude"
        case .deepseek: "DeepSeek"
        case .kimi: "Kimi"
        }
    }

    private var desktopBundleID: String? {
        switch self {
        case .chatgpt: "com.openai.chat"
        case .claude: "com.anthropic.claudefordesktop"
        case .gemini, .deepseek, .kimi: nil
        }
    }

    private var webURL: URL {
        switch self {
        case .chatgpt: URL(string: "https://chatgpt.com")!
        case .gemini: URL(string: "https://gemini.google.com/app")!
        case .claude: URL(string: "https://claude.ai/new")!
        case .deepseek: URL(string: "https://chat.deepseek.com")!
        case .kimi: URL(string: "https://kimi.moonshot.cn")!
        }
    }

    @MainActor
    func open() {
        if let bundleID = desktopBundleID,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        NSWorkspace.shared.open(webURL)
    }
}

struct LiveTranscriptPane: View {
    let model: TranscriptionModel
    var showHeader: Bool = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("实时转写").font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text(model.liveStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(18)
                Rectangle().fill(RecorderStyle.hairline).frame(height: 0.75)
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(model.liveLines.enumerated()), id: \.offset) { _, text in
                            Text(text)
                                .font(.system(size: 14))
                                .lineSpacing(4)
                        }
                        if !model.partialLine.isEmpty {
                            Text(model.partialLine)
                                .font(.system(size: 14))
                                .lineSpacing(4)
                                .foregroundStyle(.secondary)
                        }
                        if model.liveLines.isEmpty && model.partialLine.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "waveform.and.magnifyingglass")
                                    .font(.system(size: 24, weight: .light))
                                    .foregroundStyle(.tertiary)
                                Text("识别到语音后，实时字幕会逐句显示在这里。")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 72)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.liveLines) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: model.partialLine) { _, _ in reader.scrollTo("end", anchor: .bottom) }
            }

            if !model.liveLines.isEmpty {
                Rectangle().fill(RecorderStyle.hairline).frame(height: 0.75)
                HStack {
                    Text("已识别 \(model.liveLines.count) 句，停止后自动生成完整时间轴")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.liveLines.joined(separator: "\n"), forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制当前内容", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(RecorderStyle.dockBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RecorderStyle.canvasBackground)
    }
}
