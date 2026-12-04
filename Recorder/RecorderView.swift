import AppKit
import Combine
import SwiftUI

struct RecorderView: View {
    @Bindable var model: RecorderModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var recordingToTrim: RecorderModel.Recording?
    @State private var recordingToTranscribe: RecorderModel.Recording?
    @State private var libraryEdit: LibraryEdit?
    @State private var search = ""
    @State private var showLiveTranscript = true
    @State private var recordingDotPulse = false
    @FocusState private var searchFocused: Bool

    private let meterClock = Timer.publish(every: 0.06, on: .main, in: .common).autoconnect()
    private let sourceClock = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var searchTerm: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [RecorderModel.Recording] {
        let term = searchTerm
        guard !term.isEmpty else { return model.visibleRecordings }
        return model.visibleRecordings.filter {
            $0.title.localizedStandardContains(term) || $0.category?.lastPathComponent.localizedStandardContains(term) == true
        }
    }

    private var isLiveBannerVisible: Bool {
        model.transcription.liveEnabled && model.isCapturing
    }

    private var canUseSpaceForPlayback: Bool {
        model.previewRecording != nil && !searchFocused &&
        recordingToTrim == nil && recordingToTranscribe == nil && libraryEdit == nil
    }

    var body: some View {
        HStack(spacing: 0) {
            recorderRail
                .frame(width: 332)
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(width: 1)
            rightWorkspace
        }
        .background(RecorderStyle.canvasBackground)
        .navigationTitle("")
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) {
                    brandTitleView
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    brandTitleView
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: model.toggleMiniMode) {
                    Label("Mini 模式", systemImage: "pip.enter")
                        .labelStyle(.titleAndIcon)
                }
                .help("切换到 Mini 悬浮模式（⇧⌘M）")
                Button(action: model.showFolder) {
                    Label("打开文件夹", systemImage: "folder")
                        .labelStyle(.titleAndIcon)
                }
                .help("在 Finder 中打开「音乐 / 拾音」")
            }
        }
        .background {
            // Hidden keyboard shortcut triggers
            Group {
                Button("") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                if canUseSpaceForPlayback {
                    Button("") { model.togglePlaybackPause() }
                        .keyboardShortcut(.space, modifiers: [])
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onAppear {
            model.refreshRecordings()
            refreshAppsIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshRecordings()
                refreshAppsIfNeeded()
            }
        }
        .onChange(of: model.captureMode) { _, _ in refreshAppsIfNeeded() }
        .onChange(of: model.mode) { _, _ in refreshAppsIfNeeded() }
        .onChange(of: model.phase) { _, newPhase in
            if newPhase == .recording {
                showLiveTranscript = true
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    recordingDotPulse = true
                }
            } else {
                recordingDotPulse = false
            }
        }
        .onReceive(meterClock) { _ in model.tick() }
        .onReceive(sourceClock) { _ in refreshAppsIfNeeded() }
        .sheet(item: $recordingToTrim) { recording in
            RecordingTrimView(recording: recording, destination: model.trimDestination(for: recording),
                              didSave: model.didSaveTrim)
        }
        .sheet(item: $recordingToTranscribe, onDismiss: {
            model.refreshTranscriptBadges()
        }) { recording in
            TranscriptView(recording: recording, recorder: model)
        }
        .sheet(item: $libraryEdit) { edit in
            LibraryNameSheet(edit: edit) { name in
                switch edit {
                case let .rename(recording): try model.rename(recording, to: name)
                case let .category(recording):
                    try model.createCategory(name, moving: recording)
                    search = ""
                }
            }
        }
    }

    // MARK: - Toolbar Brand Header

    private var brandTitleView: some View {
        HStack(spacing: 9) {
            AppBrandBadge(size: 26)
            VStack(alignment: .leading, spacing: 0.5) {
                Text("拾音")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("录音与转写")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize()
        }
        .padding(.leading, 2)
        .padding(.trailing, 10)
        .fixedSize()
    }

    // MARK: - Left Studio Rail

    private var recorderRail: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroMonitorCard
                    sourceControls
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            transportFooter
        }
        .frame(maxHeight: .infinity)
        .background(RecorderStyle.railBackground)
    }

    private var heroMonitorCard: some View {
        let isRecording = model.phase == .recording
        let isPaused = model.phase == .paused
        return VStack(spacing: 0) {
            // Top bar: icon + status pill
            HStack {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .accessibilityHidden(true)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(isPaused ? Color(red: 1, green: 0.74, blue: 0.25) : RecorderStyle.signal)
                        .frame(width: 7, height: 7)
                        .opacity(isRecording && recordingDotPulse ? 0.35 : 1)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(.white.opacity(0.11), in: Capsule())
            }
            .padding(.horizontal, 15)
            .padding(.top, 13)

            // Center: large monospaced timer + symmetrical acoustic waveform
            VStack(spacing: 11) {
                Text(clockText)
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-1.2)
                    .foregroundStyle(.white.opacity(isPaused ? 0.68 : 1))
                    .contentTransition(.numericText())
                    .accessibilityLabel("录制时长 \(clockText)")

                HeroWaveformView(bars: model.waveBars, isRecording: isRecording)
                    .frame(height: 36)
                    .padding(.horizontal, 6)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 15)

            // Bottom frosted strip: route summary when idle, live channel bars when recording
            VStack(spacing: 0) {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(height: 0.75)

                if isRecording {
                    VStack(spacing: 6) {
                        if model.captureMode.includesInternal {
                            heroLevelRow("内录", level: model.level, quiet: model.quiet,
                                         colors: [Color(red: 0.38, green: 0.69, blue: 1), Color(red: 0.65, green: 0.85, blue: 1)])
                        }
                        if model.captureMode.includesMicrophone {
                            heroLevelRow("麦克风", level: model.microphoneLevel, quiet: model.microphoneQuiet,
                                         colors: [Color(red: 0.36, green: 0.88, blue: 0.60), Color(red: 1, green: 0.56, blue: 0.45)])
                        }
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                } else if isPaused {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(red: 1, green: 0.74, blue: 0.25))
                        Text("录制已暂停 · 点击下方继续或停止保存")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                } else {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: routeSymbol)
                                .font(.system(size: 11, weight: .semibold))
                            Text(model.captureMode.shortTitle)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize()

                        Rectangle()
                            .fill(.white.opacity(0.22))
                            .frame(width: 1, height: 11)

                        Text(model.activeRouteSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                }
            }
            .background(.white.opacity(0.085))
        }
        .background(AcousticHeroBackdrop(isRecording: isRecording, cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func heroLevelRow(_ title: String, level: Float, quiet: Bool, colors: [Color]) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .frame(width: 38, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.16))
                    Capsule()
                        .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, geo.size.width * CGFloat(min(1, max(0, level)))))
                        .animation(.linear(duration: 0.06), value: level)
                }
            }
            .frame(height: 5.5)
            .accessibilityLabel("\(title)电平")
            .accessibilityValue(quiet ? "未检测到声音" : "\(Int(level * 100))%")
            if quiet {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(RecorderStyle.signal)
                    .help("未检测到声音")
                    .accessibilityHidden(true)
            }
        }
    }

    private var sourceControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Mode header + Segmented Control (macOS Blue active state)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("录音模式")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("48kHz · M4A")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 3) {
                    ForEach(RecorderModel.CaptureMode.allCases, id: \.self) { mode in
                        let selected = model.captureMode == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                model.captureMode = mode
                            }
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : .primary.opacity(0.75))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6.5)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(RecorderStyle.modeBlue)
                                            .shadow(color: RecorderStyle.modeBlue.opacity(0.26), radius: 3, x: 0, y: 1)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(RecorderStyle.segmentedTrack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
                )
            }

            // Grouped contextual routing & transcription card
            let showInternalSection = model.captureMode.includesInternal
            let showMicSection = model.captureMode.includesMicrophone
            let showLiveSection: Bool = {
                if #available(macOS 26.0, *) { return true }
                return false
            }()

            if showInternalSection || showMicSection || showLiveSection {
                VStack(spacing: 0) {
                    if showInternalSection {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack(spacing: 8) {
                                Text("内录来源")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                HStack(spacing: 2) {
                                    ForEach(RecorderModel.SourceMode.allCases, id: \.self) { src in
                                        let active = model.mode == src
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.14)) {
                                                model.mode = src
                                            }
                                        } label: {
                                            Text(src.title)
                                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                                .foregroundStyle(active ? .primary : .secondary)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 3.5)
                                                .background {
                                                    if active {
                                                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                                            .fill(RecorderStyle.segmentedThumb)
                                                            .shadow(color: .black.opacity(0.08), radius: 1.5, x: 0, y: 1)
                                                    }
                                                }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(2)
                                .background(RecorderStyle.segmentedTrack, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                            }

                            if model.mode == .application {
                                applicationsPicker
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }

                    if showMicSection {
                        if showInternalSection {
                            Rectangle()
                                .fill(RecorderStyle.hairline)
                                .frame(height: 0.75)
                        }
                        HStack(spacing: 8) {
                            Text("麦克风")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Picker("麦克风输入", selection: $model.selectedMicrophoneUID) {
                                Text("系统默认（\(model.defaultMicrophoneName)）").tag(String?.none)
                                ForEach(model.inputDevices) { device in
                                    Text(device.channels > 2 ? "\(device.name)（\(device.channels) 通道）" : device.name)
                                        .tag(Optional(device.uid))
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(maxWidth: 186)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }

                    if #available(macOS 26.0, *) {
                        if showInternalSection || showMicSection {
                            Rectangle()
                                .fill(RecorderStyle.hairline)
                                .frame(height: 0.75)
                        }
                        HStack(spacing: 8) {
                            Toggle("实时语音转写", isOn: Binding(
                                get: { model.transcription.liveEnabled },
                                set: { model.transcription.liveEnabled = $0 }
                            ))
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12, weight: .medium))
                            Spacer(minLength: 4)
                            Picker("转写语言", selection: Binding(
                                get: { model.transcription.language },
                                set: { model.transcription.language = $0 }
                            )) {
                                ForEach(TranscriptLanguage.allCases, id: \.self) { language in
                                    Text(language.label).tag(language)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 84)
                            .opacity(model.transcription.liveEnabled ? 1 : 0.4)
                            .disabled(!model.transcription.liveEnabled)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }
                .background(RecorderStyle.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(RecorderStyle.hairline, lineWidth: 0.75)
                )
            }
        }
        .disabled(model.phase != .ready)
        .opacity(model.phase == .ready ? 1 : 0.54)
        .animation(.easeInOut(duration: 0.16), value: model.phase)
    }

    private var applicationsPicker: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Picker("录制应用", selection: $model.selectedSourceID) {
                    Text("选择应用").tag(String?.none)
                    ForEach(model.sources) { source in
                        Text(source.isPlaying ? "● \(source.name)（播放中）" : source.name)
                            .tag(Optional(source.id))
                    }
                }
                .labelsHidden()
                .disabled(model.sources.isEmpty)

                Button(action: model.refreshSources) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("刷新应用列表")
                .help("刷新应用列表")
            }
            Toggle("仅显示正在播放的应用", isOn: $model.playingOnly)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            if model.sources.isEmpty {
                Text(model.playingOnly ? "请先在目标应用中播放声音" : "请先打开要录制的应用")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
    }

    private var transportFooter: some View {
        let isCapturing = model.isCapturing
        let isPaused = model.phase == .paused
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if model.canTogglePause {
                    Button(action: model.togglePause) {
                        HStack(spacing: 6) {
                            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text(isPaused ? "继续" : "暂停")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(isPaused ? Color(red: 0.09, green: 0.11, blue: 0.16) : .primary)
                        .frame(width: 98, height: 42)
                        .background {
                            if isPaused {
                                Capsule().fill(Color(red: 1, green: 0.74, blue: 0.25))
                            } else {
                                Capsule()
                                    .fill(RecorderStyle.controlSurface)
                                    .overlay(Capsule().strokeBorder(RecorderStyle.controlBorder, lineWidth: 1))
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .help(isPaused ? "继续录音（⇧⌘P）" : "暂停录音（⇧⌘P）")
                }

                Button(action: model.toggleRecording) {
                    HStack(spacing: 8) {
                        if isCapturing {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(RecorderStyle.record)
                                .frame(width: 12, height: 12)
                        } else {
                            Image(systemName: model.phase == .waiting ? "xmark.circle" : "record.circle")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        Text(actionTitle)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(isCapturing ? RecorderStyle.stopForeground : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background {
                        if isCapturing {
                            Capsule()
                                .fill(RecorderStyle.stopBackground)
                                .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 4)
                        } else {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [RecorderStyle.recordTop, RecorderStyle.recordBottom],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                                .shadow(color: RecorderStyle.recordBottom.opacity(model.canToggle ? 0.30 : 0.08),
                                        radius: 10, x: 0, y: 5)
                        }
                    }
                    .opacity(model.canToggle ? 1 : 0.45)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)
                .help("\(actionTitle)（⌘R）")
                .disabled(!model.canToggle)
            }

            HStack(spacing: 6) {
                if let notice = model.notice {
                    Image(systemName: notice.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(notice.isWarning ? RecorderStyle.warn : RecorderStyle.ok)
                    Text(notice.message)
                        .foregroundStyle(notice.isWarning ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(transportHint)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("⌘R")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 2)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    // MARK: - Right Workspace (Library + Live Transcript Switcher + Inline Player Dock)

    private var rightWorkspace: some View {
        VStack(spacing: 0) {
            if isLiveBannerVisible {
                liveModeBanner
                Rectangle()
                    .fill(RecorderStyle.hairline)
                    .frame(height: 0.75)
            }
            if isLiveBannerVisible && showLiveTranscript {
                LiveTranscriptPane(model: model.transcription, showHeader: false)
            } else {
                libraryPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RecorderStyle.canvasBackground)
    }

    private var liveModeBanner: some View {
        let isPaused = model.phase == .paused
        return HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(isPaused ? Color(red: 1, green: 0.74, blue: 0.25) : RecorderStyle.record)
                    .frame(width: 7, height: 7)
                    .opacity(!isPaused && recordingDotPulse ? 0.35 : 1)
                Text(isPaused ? "实时转写已暂停 · \(model.transcription.language.label)" : "实时转写中 · \(model.transcription.language.label)")
                    .font(.system(size: 12, weight: .semibold))
                if !model.transcription.liveStatus.isEmpty && model.transcription.liveStatus != "正在转写" {
                    Text(model.transcription.liveStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            HStack(spacing: 2) {
                bannerTab("实时字幕", active: showLiveTranscript) { showLiveTranscript = true }
                bannerTab("查看资料库", active: !showLiveTranscript) { showLiveTranscript = false }
            }
            .padding(2)
            .background(RecorderStyle.segmentedTrack, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(RecorderStyle.rowSelected)
    }

    private func bannerTab(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(RecorderStyle.segmentedThumb)
                            .shadow(color: .black.opacity(0.08), radius: 1.5, x: 0, y: 1)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var libraryPane: some View {
        let recordings = matches
        return VStack(alignment: .leading, spacing: 0) {
            libraryHeader(count: recordings.count)
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            if recordings.isEmpty {
                emptyLibrary
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(recordings) { recording in
                            RecordingRow(
                                recording: recording,
                                duration: model.durations[recording.url],
                                hasTranscript: model.hasTranscript(for: recording),
                                isLoaded: model.previewURL == recording.url,
                                isPlaying: model.previewURL == recording.url && model.isPlayingPreview,
                                isReady: model.phase == .ready,
                                onPlay: { model.play(recording) },
                                onTranscribe: {
                                    recordingToTranscribe = recording
                                },
                                onTrim: {
                                    model.stopPreview()
                                    recordingToTrim = recording
                                },
                                menuContent: { recordingActions(recording) }
                            )
                            if recording.id != recordings.last?.id {
                                Rectangle()
                                    .fill(RecorderStyle.hairline)
                                    .frame(height: 0.75)
                                    .padding(.leading, 56)
                                    .padding(.trailing, 10)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }

            if let active = model.previewRecording {
                InlinePlayerDock(
                    recording: active,
                    isPlaying: model.isPlayingPreview,
                    currentTime: model.playbackTime,
                    duration: model.playbackDuration > 0 ? model.playbackDuration : (model.durations[active.url] ?? 0),
                    peaks: model.playbackPeaks,
                    onTogglePlay: model.togglePlaybackPause,
                    onSkip: model.skipPlayback,
                    onSeek: { model.seekPlayback(to: $0) },
                    onOpenTranscript: { recordingToTranscribe = active },
                    onOpenTrim: {
                        model.stopPreview()
                        recordingToTrim = active
                    },
                    onClose: model.stopPreview
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.previewURL)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func libraryHeader(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("录音资料库")
                    .font(.system(size: 19, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(count) 份录音")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if model.transcription.pendingCount > 0 {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("转写中 \(model.transcription.pendingCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Button {
                            model.transcription.cancelAll()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("取消全部后台转写任务")
                        .accessibilityLabel("取消全部后台转写")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RecorderStyle.pillBackground, in: Capsule())
                    .accessibilityLabel("正在处理 \(model.transcription.pendingCount) 项转写")
                }
                Button {
                    libraryEdit = .category(nil)
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 28)
                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("新建分类")
                .accessibilityLabel("新建分类")
                .disabled(model.phase != .ready)
            }

            // Search Bar
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索录音标题或分类…  ⌘F", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                if !search.isEmpty {
                    Button {
                        search = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(searchFocused ? RecorderStyle.modeBlue.opacity(0.8) : RecorderStyle.hairline, lineWidth: searchFocused ? 1.5 : 0.75)
            )

            // Horizontal Category Filter Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    categoryPill("全部录音", count: model.count(for: .all), filter: .all)
                    categoryPill("未分类", count: model.count(for: .uncategorized), filter: .uncategorized)
                    ForEach(model.categories, id: \.self) { category in
                        categoryPill(category.lastPathComponent,
                                     count: model.count(for: .category(category)),
                                     filter: .category(category))
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private func categoryPill(_ title: String, count: Int, filter: RecorderModel.LibraryFilter) -> some View {
        let active = model.libraryFilter == filter
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                model.libraryFilter = filter
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .opacity(0.68)
            }
            .foregroundStyle(active ? RecorderStyle.pillActiveForeground : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(active ? RecorderStyle.pillActiveBackground : RecorderStyle.pillBackground, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 9) {
            Image(systemName: searchTerm.isEmpty ? "waveform" : "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(searchTerm.isEmpty ? (model.libraryFilter == .all ? "暂无录音" : "此分类还没有录音") : "没有匹配的录音")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            if searchTerm.isEmpty && model.libraryFilter == .all {
                Text("点击左侧「开始录音」或按 ⌘R 开始录制")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func recordingActions(_ recording: RecorderModel.Recording) -> some View {
        if #available(macOS 26.0, *) {
            Button("转写…", systemImage: "text.bubble") {
                recordingToTranscribe = recording
            }
            .disabled(model.phase != .ready)
        }
        Button("裁剪录音…", systemImage: "scissors") {
            model.stopPreview()
            recordingToTrim = recording
        }
        .disabled(model.phase != .ready)
        Button("重命名…", systemImage: "pencil") { libraryEdit = .rename(recording) }
            .disabled(model.phase != .ready)
        Menu("移动到分类", systemImage: "folder") {
            if recording.category != nil { Button("未分类") { model.move(recording, to: nil) } }
            ForEach(model.categories.filter { $0 != recording.category }, id: \.self) { category in
                Button(category.lastPathComponent) { model.move(recording, to: category) }
            }
            Button("新建分类并移入…", systemImage: "folder.badge.plus") { libraryEdit = .category(recording) }
        }
        .disabled(model.phase != .ready)
        Divider()
        Button("在 Finder 中显示", systemImage: "arrow.up.forward.app") {
            NSWorkspace.shared.activateFileViewerSelecting([recording.url])
        }
        Button("移到废纸篓", systemImage: "trash", role: .destructive) { model.trash(recording) }
            .disabled(model.phase != .ready)
    }

    // MARK: - Helpers

    private func refreshAppsIfNeeded() {
        if model.captureMode.includesInternal && model.mode == .application {
            model.refreshSources()
        } else if model.captureMode.includesMicrophone {
            model.refreshMicrophoneName()
        }
    }

    private var routeSymbol: String {
        switch model.captureMode {
        case .internalOnly: "macwindow"
        case .mixed: "waveform.and.mic"
        case .microphoneOnly: "mic"
        }
    }

    private var status: String {
        switch model.phase {
        case .ready: "就绪"
        case .waiting: "等待声音"
        case .starting: "准备中"
        case .recording: "录制中"
        case .paused: "已暂停"
        case .saving: "保存中"
        }
    }

    private var actionTitle: String {
        switch model.phase {
        case .ready: "开始录音"
        case .waiting: "取消等待"
        case .starting: "准备中…"
        case .recording, .paused: "停止并保存"
        case .saving: "保存中…"
        }
    }

    private var transportHint: String {
        switch model.phase {
        case .ready:
            if !model.canToggle { return "请先选择要录制的应用" }
            return "自动保存至「音乐 / 拾音」"
        case .waiting: return "目标应用播放后自动开始"
        case .starting: return "请查看 macOS 录音授权提示"
        case .recording: return "停止后自动封装 M4A"
        case .paused: return "已暂停 · 可继续或停止保存"
        case .saving: return "正在写入 M4A 文件"
        }
    }

    private var clockText: String {
        formatShortClock(model.elapsed)
    }
}

// MARK: - Library Recording Row with Hover Quick Actions

private struct RecordingRow<MenuContent: View>: View {
    let recording: RecorderModel.Recording
    let duration: TimeInterval?
    let hasTranscript: Bool
    let isLoaded: Bool
    let isPlaying: Bool
    let isReady: Bool
    let onPlay: () -> Void
    let onTranscribe: () -> Void
    let onTrim: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 11) {
            Button(action: onPlay) {
                HStack(spacing: 11) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isPlaying ? .white : RecorderStyle.record)
                        .offset(x: isPlaying ? 0 : 1)
                        .frame(width: 34, height: 34)
                        .background(isPlaying ? RecorderStyle.record : RecorderStyle.recordSoft, in: Circle())

                    VStack(alignment: .leading, spacing: 3) {
                        Text(recording.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let duration, duration > 0 {
                                Text(formatShortClock(duration))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary.opacity(0.68))
                                Text("·").foregroundStyle(.tertiary)
                            }
                            Text(recording.date.formatted(date: .abbreviated, time: .shortened))
                                .layoutPriority(1)
                            if let category = recording.category {
                                Text("·").foregroundStyle(.tertiary)
                                Text(category.lastPathComponent)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1)
                                    .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .lineLimit(1)
                            }
                            if hasTranscript {
                                Label("已转写", systemImage: "text.alignleft")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(RecorderStyle.ok)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "暂停回听 \(recording.title)" : "回听 \(recording.title)")
            .disabled(!isReady)

            // Hover-reveal quick actions (resting state stays serene with only ellipsis)
            HStack(spacing: 4) {
                if isHovered || isLoaded {
                    if #available(macOS 26.0, *) {
                        Button(action: onTranscribe) {
                            Text("转写")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .frame(height: 25)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isReady)
                    }
                    Button(action: onTrim) {
                        Text("裁剪")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 25)
                            .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!isReady)
                }

                Menu {
                    menuContent()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("录音操作 \(recording.title)")
                .help("更多操作")
            }
        }
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isLoaded ? RecorderStyle.rowSelected : (isHovered ? RecorderStyle.rowHover : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .contextMenu { menuContent() }
    }
}

// MARK: - Inline Bottom Waveform Player Dock

private struct InlinePlayerDock: View {
    let recording: RecorderModel.Recording
    let isPlaying: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    let peaks: [Float]
    let onTogglePlay: () -> Void
    let onSkip: (TimeInterval) -> Void
    let onSeek: (TimeInterval) -> Void
    let onOpenTranscript: () -> Void
    let onOpenTrim: () -> Void
    let onClose: () -> Void

    private var progress: Double {
        duration > 0 ? min(1, max(0, currentTime / duration)) : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            HStack(spacing: 12) {
                // Transport cluster
                HStack(spacing: 4) {
                    Button { onSkip(-10) } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("快退 10 秒")

                    Button(action: onTogglePlay) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: isPlaying ? 0 : 1)
                            .frame(width: 34, height: 34)
                            .background(RecorderStyle.record, in: Circle())
                            .shadow(color: RecorderStyle.record.opacity(0.28), radius: 5, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help(isPlaying ? "暂停（空格）" : "播放（空格）")

                    Button { onSkip(10) } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("快进 10 秒")
                }

                // Title + Interactive Mini Waveform Scrubber
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(recording.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(formatShortClock(currentTime)) / \(formatShortClock(duration))")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        Canvas { context, size in
                            let barCount = max(24, min(96, Int(size.width / 3.5)))
                            let step = size.width / CGFloat(barCount)
                            let barWidth = max(1.5, step * 0.58)
                            for index in 0..<barCount {
                                let ratio = Double(index) / Double(barCount)
                                let peak: Float
                                if !peaks.isEmpty {
                                    let pIdx = min(peaks.count - 1, Int(ratio * Double(peaks.count)))
                                    peak = max(0.14, pow(peaks[pIdx], 0.65))
                                } else {
                                    peak = 0.28
                                }
                                let h = max(3, CGFloat(peak) * (size.height - 2))
                                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: barWidth, height: h)
                                context.fill(
                                    Path(roundedRect: rect, cornerRadius: 1),
                                    with: .color(ratio <= progress ? RecorderStyle.record : RecorderStyle.waveIdle)
                                )
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    guard duration > 0, geo.size.width > 0 else { return }
                                    let pct = min(1, max(0, Double(value.location.x / geo.size.width)))
                                    onSeek(pct * duration)
                                }
                        )
                    }
                    .frame(height: 22)
                    .accessibilityLabel("播放进度波形")
                    .accessibilityValue("\(formatShortClock(currentTime)) / \(formatShortClock(duration))")
                }

                // Direct quick buttons
                HStack(spacing: 5) {
                    Rectangle()
                        .fill(RecorderStyle.hairline)
                        .frame(width: 1, height: 22)
                        .padding(.trailing, 3)

                    if #available(macOS 26.0, *) {
                        Button(action: onOpenTranscript) {
                            Text("转写")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    Button(action: onOpenTrim) {
                        Text("裁剪")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("收起播放器")
                    .accessibilityLabel("收起播放器")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
        }
        .background(RecorderStyle.dockBackground)
    }
}

func formatShortClock(_ time: TimeInterval) -> String {
    let seconds = max(0, Int(time.rounded(.down)))
    if seconds >= 3600 {
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

// MARK: - Library Name / Category Sheet

private enum LibraryEdit: Identifiable {
    case rename(RecorderModel.Recording)
    case category(RecorderModel.Recording?)

    var id: String { title }

    var title: String {
        switch self {
        case .rename: "重命名录音"
        case .category: "新建分类"
        }
    }

    var initialName: String {
        if case let .rename(recording) = self { return recording.title }
        return ""
    }

    var placeholder: String {
        switch self {
        case .rename: "录音名称"
        case .category: "分类名称"
        }
    }
}

private struct LibraryNameSheet: View {
    let edit: LibraryEdit
    let confirm: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.title).font(.title3.bold())
            TextField(edit.placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .accessibilityLabel(edit.placeholder)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.caption)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
                    .recorderProminent()
                    .tint(RecorderStyle.record)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 360)
        .onAppear {
            name = edit.initialName
            nameFocused = true
        }
    }

    private func save() {
        do {
            try confirm(name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
