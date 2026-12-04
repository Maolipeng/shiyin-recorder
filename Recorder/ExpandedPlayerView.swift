import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExpandedPlayerView: View {
    let recording: RecorderModel.Recording
    let recorder: RecorderModel
    let onOpenTrim: () -> Void
    let onEditBookmark: (RecordingBookmark) -> Void
    let onRemoveBookmark: (RecordingBookmark) -> Void
    let onCollapse: () -> Void

    @State private var key: String?
    @State private var language = TranscriptLanguage.mandarin
    @State private var searchQuery = ""
    @State private var autoFollow = true
    @State private var displayMode: TranscriptDisplayMode = .bilingual
    @State private var isTranslating = false
    @State private var translationTrigger: DocumentTranslationTrigger?
    @State private var copiedFeedback: String?
    @State private var error: String?
    @FocusState private var searchFocused: Bool

    private var transcription: TranscriptionModel { recorder.transcription }
    private var state: TranscriptionModel.State? { key.flatMap { transcription.documents[$0] } }

    private var busy: Bool {
        switch state {
        case .preparing, .transcribing: true
        default: false
        }
    }

    private var isPlaying: Bool {
        recorder.previewURL == recording.url && recorder.isPlayingPreview
    }

    private var currentTime: TimeInterval {
        recorder.previewURL == recording.url ? recorder.playbackTime : 0
    }

    private var duration: TimeInterval {
        if recorder.previewURL == recording.url, recorder.playbackDuration > 0 {
            return recorder.playbackDuration
        }
        return recorder.durations[recording.url] ?? 0
    }

    private var progress: Double {
        duration > 0 ? min(1, max(0, currentTime / duration)) : 0
    }

    private var peaks: [Float] {
        recorder.previewURL == recording.url ? recorder.playbackPeaks : []
    }

    private var recordingBookmarks: [RecordingBookmark] {
        recorder.bookmarks(for: recording)
    }

    private var isCustomRate: Bool {
        abs(recorder.playbackRate - 1.0) > 0.01
    }

    var body: some View {
        VStack(spacing: 14) {
            heroPlaybackStage
            if !recordingBookmarks.isEmpty {
                bookmarkStrip
            }
            if let copiedFeedback {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                    Text(copiedFeedback)
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(RecorderStyle.ok)
                .padding(.horizontal, 4)
                .transition(.opacity)
            }
            if let error {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                    Text(error)
                        .font(.system(size: 12))
                    Spacer()
                }
                .foregroundStyle(RecorderStyle.warn)
                .padding(.horizontal, 4)
            }
            syncedTranscriptCard
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RecorderStyle.canvasBackground)
        .background {
            Group {
                Button("") { onCollapse() }
                    .keyboardShortcut(.escape, modifiers: [])
                if !searchFocused {
                    Button("") { recorder.skipPlayback(by: -5) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button("") { recorder.skipPlayback(by: 5) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onAppear {
            loadTranscriptKey()
        }
        .onChange(of: recording.url) { _, _ in
            searchQuery = ""
            error = nil
            isTranslating = false
            translationTrigger = nil
            loadTranscriptKey()
        }
        .attachDocumentTranslation(
            trigger: translationTrigger,
            onProgress: { active in
                isTranslating = active
                if active { error = nil }
            },
            onComplete: { map, target in
                guard let key else { return }
                do {
                    try transcription.applyDocumentTranslations(map, targetLanguage: target, for: key)
                    displayMode = .bilingual
                    copiedFeedback = "已完成离线翻译（→ \(target.label)）"
                    recorder.refreshTranscriptBadges()
                    Task {
                        try? await Task.sleep(for: .seconds(2.4))
                        if copiedFeedback == "已完成离线翻译（→ \(target.label)）" { copiedFeedback = nil }
                    }
                } catch {
                    self.error = "保存译文失败：\(error.localizedDescription)"
                }
            },
            onError: { message in
                self.error = message
            }
        )
    }

    // MARK: - Top Midnight-Navy Acoustic Stage

    private var heroPlaybackStage: some View {
        VStack(spacing: 14) {
            // Header row: Title + metadata + quick actions + collapse
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recording.title)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 7) {
                        Text(formatCompactDate(recording.date))
                        if let category = recording.category {
                            Text("·").opacity(0.45)
                            Text(category.lastPathComponent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        if recorder.hasStems(for: recording) {
                            Text("·").opacity(0.45)
                            Label("双轨分轨", systemImage: "waveform.path")
                                .foregroundStyle(Color(red: 0.56, green: 0.78, blue: 1.0))
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.70))
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    if case let .ready(document) = state {
                        aiShareMenu(document: document)
                        exportMenu(document: document)
                    }

                    Button(action: onOpenTrim) {
                        Label("裁剪", systemImage: "scissors")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("裁剪录音")

                    Button(action: onCollapse) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("收起")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("收起放大播放器（Esc）")
                }
                .fixedSize()
            }

            // Large high-density interactive waveform scrubber
            VStack(spacing: 6) {
                GeometryReader { geo in
                    Canvas { context, size in
                        let barCount = max(48, min(180, Int(size.width / 4.0)))
                        let step = size.width / CGFloat(barCount)
                        let barWidth = max(2.0, step * 0.56)
                        let playheadX = CGFloat(progress) * size.width

                        for index in 0..<barCount {
                            let ratio = Double(index) / Double(barCount)
                            let peak: Float
                            if !peaks.isEmpty {
                                let pIdx = min(peaks.count - 1, Int(ratio * Double(peaks.count)))
                                peak = max(0.12, pow(peaks[pIdx], 0.62))
                            } else {
                                peak = 0.24
                            }
                            let h = max(4, CGFloat(peak) * (size.height - 8))
                            let rect = CGRect(
                                x: CGFloat(index) * step,
                                y: (size.height - h) / 2,
                                width: barWidth,
                                height: h
                            )
                            let color = ratio <= progress ? RecorderStyle.record : Color.white.opacity(0.24)
                            context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(color))
                        }

                        // Bookmark pins
                        if duration > 0, !recordingBookmarks.isEmpty {
                            for mark in recordingBookmarks {
                                let ratio = min(1, max(0, mark.time / duration))
                                let mx = CGFloat(ratio) * size.width
                                var pin = Path()
                                pin.move(to: CGPoint(x: mx, y: 5))
                                pin.addLine(to: CGPoint(x: mx, y: size.height - 2))
                                context.stroke(pin, with: .color(RecorderStyle.warn), lineWidth: 1.5)
                                let dot = CGRect(x: mx - 3, y: 0, width: 6, height: 6)
                                context.fill(Path(ellipseIn: dot), with: .color(RecorderStyle.warn))
                            }
                        }

                        // Luminous playhead needle
                        if duration > 0 {
                            let needle = CGRect(x: max(0, min(size.width - 2, playheadX - 1)), y: 2, width: 2, height: size.height - 4)
                            context.fill(Path(roundedRect: needle, cornerRadius: 1), with: .color(.white.opacity(0.92)))
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard duration > 0, geo.size.width > 0 else { return }
                                let ratio = min(1, max(0, Double(value.location.x / geo.size.width)))
                                recorder.seekPlayback(to: ratio * duration)
                            }
                    )
                }
                .frame(height: 68)

                HStack {
                    Text(formatShortClock(currentTime))
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                    Spacer()
                    Text(formatShortClock(duration))
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.62))
                }
            }

            // Centered Transport + Speed + Bookmark + Auto-Follow Toggle
            HStack(spacing: 10) {
                HStack(spacing: 6) {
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
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(isCustomRate ? RecorderStyle.record : .white.opacity(0.88))
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(
                                isCustomRate ? RecorderStyle.record.opacity(0.20) : Color.white.opacity(0.12),
                                in: Capsule()
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("调整回放倍速")

                    Button {
                        recorder.addBookmark(to: recording, at: currentTime)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 10))
                            Text("标记重点")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(RecorderStyle.warn)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(RecorderStyle.warn.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("在当前时间点添加重点标记")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 14) {
                    Button { recorder.skipPlayback(by: -15) } label: {
                        Image(systemName: "gobackward.15")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("快退 15 秒")

                    Button(action: recorder.togglePlaybackPause) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: isPlaying ? 0 : 1.5)
                            .frame(width: 42, height: 42)
                            .background(RecorderStyle.record, in: Circle())
                            .shadow(color: RecorderStyle.record.opacity(0.45), radius: 10, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .help(isPlaying ? "暂停（空格）" : "播放（空格）")

                    Button { recorder.skipPlayback(by: 15) } label: {
                        Image(systemName: "goforward.15")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("快进 15 秒")
                }

                HStack(spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            autoFollow.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                                .font(.system(size: 11, weight: .semibold))
                            Text(autoFollow ? "声文同步" : "自由浏览")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(autoFollow ? .white : .white.opacity(0.66))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            autoFollow ? RecorderStyle.modeBlue.opacity(0.75) : Color.white.opacity(0.11),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .help(autoFollow ? "播放时自动跟随滚动到当前句（点击可暂停跟随）" : "点击重新开启播放自动跟随")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(18)
        .background(
            AcousticHeroBackdrop(isRecording: isPlaying, cornerRadius: 16)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
    }

    // MARK: - Bookmark Strip

    private var bookmarkStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(recordingBookmarks) { mark in
                    Button {
                        recorder.seekPlayback(to: mark.time, autoPlay: true)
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
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(RecorderStyle.pillBackground, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("编辑备注…") { onEditBookmark(mark) }
                        Button("删除标记", role: .destructive) { onRemoveBookmark(mark) }
                    }
                    .help("点击跳转到 \(mark.timestamp)（右键可编辑或删除）")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Synced Transcript Card

    private var syncedTranscriptCard: some View {
        VStack(spacing: 0) {
            // Card top bar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(RecorderStyle.record)
                    Text("声文同步文稿")
                        .font(.system(size: 13, weight: .semibold))
                    if case let .ready(document) = state {
                        Text("共 \(document.cues.count) 句 · 点击任意句子跳转原声")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if case let .ready(document) = state {
                    HStack(spacing: 6) {
                        translationMenu(document: document)

                        if document.hasTranslations {
                            Picker("显示模式", selection: $displayMode) {
                                ForEach(TranscriptDisplayMode.allCases, id: \.self) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 118)
                        }

                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("搜索文稿…", text: $searchQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .focused($searchFocused)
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
                        .frame(width: 132, height: 26)
                        .background(RecorderStyle.canvasBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
                        )

                        Button {
                            copyText(document.plainText, feedback: "已复制完整文稿")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 26, height: 26)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("复制全文")

                        HStack(spacing: 4) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("拖给 AI")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                        .help("按住拖动 .md 文稿到 ChatGPT / Gemini / Claude")

                        if #available(macOS 26.0, *) {
                            Menu {
                                ForEach(TranscriptLanguage.allCases, id: \.self) { lang in
                                    Button {
                                        language = lang
                                        startTranscription()
                                    } label: {
                                        Text("以\(lang.label)重新转写")
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("更换语言重新转写")
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            // Main transcript body
            Group {
                switch state {
                case let .ready(document):
                    syncedTranscriptList(document: document)
                case .preparing:
                    transcribingPlaceholder("正在准备本地语音模型…")
                case .transcribing:
                    transcribingPlaceholder("正在转写整份录音，完成后自动开启声文同步…")
                case let .failed(message):
                    emptyTranscriptPrompt(message: message, isError: true)
                case nil:
                    emptyTranscriptPrompt(
                        message: "转写完成后即可在此边听边看，文字随声音实时高亮滚动，点击任意句子直达原声。",
                        isError: false
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
        )
    }

    private func syncedTranscriptList(document: TranscriptDocument) -> some View {
        let term = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cues = term.isEmpty
            ? document.cues
            : document.cues.filter {
                $0.text.localizedStandardContains(term)
                    || ($0.translatedText?.localizedStandardContains(term) == true)
                    || ($0.speaker?.label.localizedStandardContains(term) == true)
            }
        let activeIndex = TranscriptDocument.activeCueIndex(in: cues, at: currentTime)

        return Group {
            if cues.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("没有匹配「\(term)」的句子")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(cues.enumerated()), id: \.offset) { index, cue in
                                    let isActive = index == activeIndex
                                    syncedCueRow(cue: cue, isActive: isActive)
                                        .id(index)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onAppear {
                            if autoFollow, let activeIndex {
                                proxy.scrollTo(activeIndex, anchor: .center)
                            }
                        }
                        .onChange(of: activeIndex) { _, newIndex in
                            guard autoFollow, term.isEmpty, let newIndex else { return }
                            withAnimation(.easeInOut(duration: 0.32)) {
                                proxy.scrollTo(newIndex, anchor: .center)
                            }
                        }
                        .onChange(of: autoFollow) { _, enabled in
                            guard enabled, let activeIndex else { return }
                            withAnimation(.easeInOut(duration: 0.32)) {
                                proxy.scrollTo(activeIndex, anchor: .center)
                            }
                        }

                        if !autoFollow, let activeIndex {
                            Button {
                                autoFollow = true
                                withAnimation(.easeInOut(duration: 0.32)) {
                                    proxy.scrollTo(activeIndex, anchor: .center)
                                }
                            } label: {
                                Label("回到当前句", systemImage: "scope")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(RecorderStyle.modeBlue, in: Capsule())
                                    .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(14)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        }
                    }
                }
            }
        }
    }

    private func syncedCueRow(cue: TranscriptCue, isActive: Bool) -> some View {
        let cueSpan = max(0.25, cue.end - cue.start)
        let sentenceProgress = isActive ? min(1, max(0, (currentTime - cue.start) / cueSpan)) : 0

        return Button {
            recorder.seekPlayback(to: cue.start, autoPlay: true)
            autoFollow = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    // Timestamp badge with animated waveform when actively speaking
                    HStack(spacing: 4) {
                        if isActive {
                            Image(systemName: isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                        }
                        Text(cue.timestamp)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(isActive ? .white : RecorderStyle.record)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        isActive ? RecorderStyle.record : RecorderStyle.recordSoft,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )

                    if let speaker = cue.speaker {
                        Text(speaker.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(speaker == .me ? RecorderStyle.modeBlue : Color.purple)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                (speaker == .me ? RecorderStyle.modeBlue : Color.purple).opacity(0.13),
                                in: Capsule()
                            )
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(cue.displayText(for: displayMode))
                            .font(.system(size: isActive ? 14.5 : 13.5, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .opacity(isActive ? 1.0 : (isPlaying ? 0.72 : 0.88))
                            .lineSpacing(3.5)
                            .multilineTextAlignment(.leading)

                        if displayMode == .bilingual, let translated = cue.translatedText, !translated.isEmpty {
                            Text(translated)
                                .font(.system(size: isActive ? 13 : 12.5, weight: isActive ? .medium : .regular))
                                .foregroundStyle(RecorderStyle.modeBlue)
                                .opacity(isActive ? 1.0 : (isPlaying ? 0.78 : 0.90))
                                .lineSpacing(3)
                                .multilineTextAlignment(.leading)
                        }
                    }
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

                // Subtle real-time progress hairline inside the active sentence card
                if isActive {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(RecorderStyle.record.opacity(0.14))
                            Capsule()
                                .fill(RecorderStyle.record.opacity(0.75))
                                .frame(width: max(4, geo.size.width * CGFloat(sentenceProgress)))
                        }
                    }
                    .frame(height: 2.5)
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, isActive ? 10 : 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? RecorderStyle.recordSoft.opacity(0.72) : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isActive ? RecorderStyle.record.opacity(0.32) : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.18), value: isActive)
    }

    private func transcribingPlaceholder(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            if let key {
                Button("取消转写") {
                    transcription.cancel(key)
                }
                .controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyTranscriptPrompt(message: String, isError: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: isError ? "exclamationmark.triangle" : "text.bubble")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(isError ? RecorderStyle.warn : .secondary)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            if #available(macOS 26.0, *) {
                HStack(spacing: 8) {
                    Picker("录音语言", selection: $language) {
                        ForEach(TranscriptLanguage.allCases, id: \.self) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()

                    Button(isError ? "重试本地转写" : "开始本地转写", action: startTranscription)
                        .recorderProminent()
                        .tint(RecorderStyle.record)
                        .disabled(key == nil || busy)
                }
                .padding(.top, 4)
            } else {
                Text("本地语音转写需要 macOS 26 或更高版本。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Translation, AI & Export Menus

    private func translationMenu(document: TranscriptDocument) -> some View {
        let availableTargets = TranslationLanguage.allCases.filter {
            !$0.isSameLanguage(asSourceIdentifier: document.language)
        }
        return Menu {
            if TranslationCompatibility.isFrameworkAvailableOnCurrentOS {
                Section("本机离线翻译为…") {
                    ForEach(availableTargets) { target in
                        Button {
                            triggerTranslation(document: document, target: target)
                        } label: {
                            if document.translatedLanguage == target.rawValue {
                                Label(target.label, systemImage: "checkmark")
                            } else {
                                Text(target.label)
                            }
                        }
                    }
                }
                if document.hasTranslations, let key {
                    Divider()
                    Button("清除译文", role: .destructive) {
                        do {
                            try transcription.clearDocumentTranslations(for: key)
                            recorder.refreshTranscriptBadges()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            } else {
                Text("本机离线翻译需要 macOS 15.0 或更高版本")
            }
        } label: {
            HStack(spacing: 4) {
                if isTranslating {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "translate")
                        .font(.system(size: 11, weight: .medium))
                }
                Text(isTranslating ? "翻译中" : (document.hasTranslations ? "译文" : "翻译"))
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(document.hasTranslations ? RecorderStyle.modeBlue : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                document.hasTranslations ? RecorderStyle.modeBlue.opacity(0.12) : RecorderStyle.pillBackground,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isTranslating)
        .help(TranslationCompatibility.isFrameworkAvailableOnCurrentOS
              ? "将完整文稿本机离线翻译为其他语言（支持双语对照）"
              : "本机离线翻译需要 macOS 15.0 或更高版本")
    }

    private func triggerTranslation(document: TranscriptDocument, target: TranslationLanguage) {
        error = nil
        translationTrigger = DocumentTranslationTrigger(
            sourceIdentifier: document.language,
            target: target,
            texts: document.cues.map(\.text)
        )
    }

    private func aiShareMenu(document: TranscriptDocument) -> some View {
        Menu {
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
        } label: {
            Label("发给 AI", systemImage: "sparkles")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("将带重点标记与说话人的文稿发给 AI")
    }

    private func exportMenu(document: TranscriptDocument) -> some View {
        Menu {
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
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 26, height: 26)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("导出转写文稿")
    }

    // MARK: - Helpers

    private func loadTranscriptKey() {
        do {
            let identifier = try TranscriptStore.key(for: recording.url)
            transcription.load(identifier)
            key = identifier
            language = transcription.language
            if case let .ready(document) = transcription.documents[identifier],
               let original = TranscriptLanguage(rawValue: document.language) {
                language = original
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func startTranscription() {
        error = nil
        do {
            try transcription.transcribe(
                recording.url,
                language: language,
                labelDualTrackSpeakers: recorder.settings.autoLabelDualTrackSpeakers
            )
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func bookmarkNear(cue: TranscriptCue) -> RecordingBookmark? {
        recordingBookmarks.first { mark in
            mark.time >= max(0, cue.start - 1.5) && mark.time <= cue.end + 1.5
        }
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
