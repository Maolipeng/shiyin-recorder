import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct RecorderView: View {
    private enum CompactTab: Hashable {
        case record, liveTranscript, library
    }

    @Bindable var model: RecorderModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openSettings) private var openSettings
    @State private var recordingToTrim: RecorderModel.Recording?
    @State private var recordingToTranscribe: RecorderModel.Recording?
    @State private var libraryEdit: LibraryEdit?
    @State private var bookmarkToEdit: BookmarkEditTarget?
    @State private var search = ""
    @State private var showLiveTranscript = true
    @State private var compactTab: CompactTab = .record
    @State private var containerWidth: CGFloat = 880
    @State private var isDropTargeted = false
    @State private var isPlayerExpanded = false
    @State private var recordingDotPulse = false
    @State private var liveTranslationSupport: TranslationPairSupport = .checking
    @State private var languagePackDownloadRequest: (id: UUID, sourceIdentifier: String, target: TranslationLanguage)?
    @FocusState private var searchFocused: Bool

    private static let compactBreakpoint: CGFloat = 660
    private var isCompactLayout: Bool { containerWidth < Self.compactBreakpoint }
    private var isNarrowToolbar: Bool { containerWidth < 520 }
    private var isCompactDock: Bool { (isCompactLayout ? containerWidth : max(0, containerWidth - 317)) < 470 }

    private let sourceClock = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var searchTerm: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [RecorderModel.SearchMatch] {
        model.searchMatches(query: searchTerm)
    }

    private var isLiveBannerVisible: Bool {
        model.transcription.liveEnabled && model.isCapturing
    }

    private var canUseSpaceForPlayback: Bool {
        model.previewRecording != nil && !searchFocused &&
        recordingToTrim == nil && recordingToTranscribe == nil && libraryEdit == nil && bookmarkToEdit == nil
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if proxy.size.width < Self.compactBreakpoint {
                    compactWorkspace
                } else {
                    HStack(spacing: 0) {
                        recorderRail
                            .frame(width: 316)
                        Rectangle()
                            .fill(RecorderStyle.hairline)
                            .frame(width: 1)
                        rightWorkspace
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { containerWidth = proxy.size.width }
            .onChange(of: proxy.size.width) { _, newWidth in
                containerWidth = newWidth
            }
        }
        .background(RecorderStyle.canvasBackground)
        .overlay {
            if isPlayerExpanded, let active = model.previewRecording {
                ExpandedPlayerView(
                    recording: active,
                    recorder: model,
                    onOpenTrim: {
                        model.stopPreview()
                        isPlayerExpanded = false
                        recordingToTrim = active
                    },
                    onEditBookmark: { mark in bookmarkToEdit = .saved(active, mark) },
                    onRemoveBookmark: { mark in model.removeBookmark(mark.id, for: active) },
                    onCollapse: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            isPlayerExpanded = false
                        }
                        model.refreshTranscriptBadges()
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if isDropTargeted {
                dropImportOverlay
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: isPlayerExpanded)
        .animation(.easeOut(duration: 0.14), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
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
                    if isNarrowToolbar {
                        Label("Mini 模式", systemImage: "pip.enter")
                            .labelStyle(.iconOnly)
                    } else {
                        Label("Mini 模式", systemImage: "pip.enter")
                            .labelStyle(.titleAndIcon)
                    }
                }
                .help("切换到 Mini 悬浮模式（⇧⌘M）")
                Button(action: model.showFolder) {
                    if isNarrowToolbar {
                        Label("打开文件夹", systemImage: "folder")
                            .labelStyle(.iconOnly)
                    } else {
                        Label("打开文件夹", systemImage: "folder")
                            .labelStyle(.titleAndIcon)
                    }
                }
                .help("在 Finder 中打开「音乐 / 拾音」")
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Label("设置", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                }
                .help("偏好设置（⌘,）")
            }
        }
        .background {
            // Hidden keyboard shortcut triggers
            Group {
                Button("") {
                    if isCompactLayout { compactTab = .library }
                    searchFocused = true
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("") {
                    if isCompactLayout { compactTab = .library }
                    model.openImportPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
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
            refreshLiveTranslationSupport()
        }
        .onChange(of: model.transcription.language) { _, newSource in
            if model.settings.liveTranslationEnabled,
               model.settings.translationTargetLanguage.isSameLanguage(as: newSource) {
                model.settings.translationTargetLanguage = TranslationLanguage.recommendedTarget(for: newSource)
            }
            refreshLiveTranslationSupport()
        }
        .onChange(of: model.settings.translationTargetLanguage) { _, _ in
            refreshLiveTranslationSupport()
        }
        .onChange(of: model.settings.liveTranslationEnabled) { _, enabled in
            if enabled && model.settings.translationTargetLanguage.isSameLanguage(as: model.transcription.language) {
                model.settings.translationTargetLanguage = TranslationLanguage.recommendedTarget(for: model.transcription.language)
            }
            refreshLiveTranslationSupport()
        }
        .attachLanguagePackDownload(request: languagePackDownloadRequest) { _ in
            refreshLiveTranslationSupport()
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
            if newPhase != .ready && isPlayerExpanded {
                isPlayerExpanded = false
            }
            if newPhase == .recording {
                showLiveTranscript = true
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    recordingDotPulse = true
                }
            } else {
                recordingDotPulse = false
                if compactTab == .liveTranscript {
                    compactTab = .library
                }
            }
        }
        .onChange(of: model.previewURL) { _, url in
            if url == nil && isPlayerExpanded {
                isPlayerExpanded = false
            }
        }
        .onChange(of: model.isMiniMode) { _, mini in
            if mini && isPlayerExpanded {
                isPlayerExpanded = false
            }
        }
        .onReceive(sourceClock) { _ in refreshAppsIfNeeded() }
        .sheet(item: $recordingToTrim) { recording in
            RecordingTrimView(recording: recording, destination: model.trimDestination(for: recording),
                              bookmarks: model.bookmarks(for: recording), didSave: model.didSaveTrim)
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
        .sheet(item: $bookmarkToEdit) { target in
            BookmarkNoteSheet(target: target) { note in
                switch target {
                case let .live(bookmark):
                    model.updateLiveBookmark(bookmark.id, note: note)
                case let .saved(recording, bookmark):
                    model.updateBookmark(bookmark.id, for: recording, note: note)
                }
            } onDelete: {
                switch target {
                case let .live(bookmark):
                    model.removeLiveBookmark(bookmark.id)
                case let .saved(recording, bookmark):
                    model.removeBookmark(bookmark.id, for: recording)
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

    // MARK: - Responsive Single-Column Workspace (< 660pt)

    private var compactWorkspace: some View {
        VStack(spacing: 0) {
            compactTabBar
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            switch compactTab {
            case .record:
                recorderRail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .liveTranscript:
                if isLiveBannerVisible {
                    VStack(spacing: 0) {
                        compactStickyRecordingBar
                        LiveTranscriptPane(model: model.transcription, showHeader: false)
                    }
                } else {
                    libraryPane
                }
            case .library:
                VStack(spacing: 0) {
                    if model.isCapturing {
                        compactStickyRecordingBar
                    }
                    libraryPane
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(compactTab == .record ? RecorderStyle.railBackground : RecorderStyle.canvasBackground)
    }

    private var compactTabBar: some View {
        HStack(spacing: 3) {
            compactTabButton(
                title: "录制",
                badge: nil,
                dotColor: model.phase == .recording ? RecorderStyle.record : (model.phase == .paused ? RecorderStyle.warn : nil),
                active: compactTab == .record
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { compactTab = .record }
            }

            if isLiveBannerVisible {
                compactTabButton(
                    title: "实时字幕",
                    badge: nil,
                    dotColor: nil,
                    active: compactTab == .liveTranscript
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) { compactTab = .liveTranscript }
                }
            }

            compactTabButton(
                title: "资料库",
                badge: model.recordings.isEmpty ? nil : "\(model.recordings.count)",
                dotColor: nil,
                active: compactTab == .library
            ) {
                withAnimation(.easeInOut(duration: 0.16)) { compactTab = .library }
            }
        }
        .padding(3)
        .background(RecorderStyle.segmentedTrack, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RecorderStyle.canvasBackground)
    }

    private func compactTabButton(title: String, badge: String?, dotColor: Color?, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)
                        .opacity(model.phase == .recording && recordingDotPulse ? 0.35 : 1)
                }
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .opacity(0.68)
                }
            }
            .foregroundStyle(active ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 27)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(RecorderStyle.segmentedThumb)
                        .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var compactStickyRecordingBar: some View {
        let isRecording = model.phase == .recording
        let isPaused = model.phase == .paused
        return HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { compactTab = .record }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(isPaused ? Color(red: 1, green: 0.74, blue: 0.25) : RecorderStyle.signal)
                        .frame(width: 7, height: 7)
                        .opacity(isRecording && recordingDotPulse ? 0.35 : 1)
                    Text(clockText)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(isPaused ? 0.72 : 1))
                    HeroWaveformView(bars: model.waveBars, isRecording: isRecording, barCountLimit: 15)
                        .frame(width: 58, height: 18)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回录制界面")

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button { model.addLiveBookmark() } label: {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.30))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("标记重点（⌘K）")

                Button(action: model.togglePause) {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(isPaused ? Color(red: 0.08, green: 0.11, blue: 0.18) : .white)
                        .offset(x: isPaused ? 0.5 : 0)
                        .frame(width: 26, height: 26)
                        .background(isPaused ? Color(red: 1, green: 0.74, blue: 0.25) : .white.opacity(0.16), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(isPaused ? "继续录音" : "暂停录音")

                Button(action: model.toggleRecording) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(RecorderStyle.record)
                        .frame(width: 9.5, height: 9.5)
                        .frame(width: 26, height: 26)
                        .background(.white, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("停止并保存（⌘R）")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(AcousticHeroBackdrop(isRecording: isRecording, cornerRadius: 11))
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    // MARK: - Left Studio Rail

    private var recorderRail: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroMonitorCard
                    if model.isCapturing && !model.liveBookmarks.isEmpty {
                        liveBookmarksStrip
                    }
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

                        if model.transcription.liveEnabled {
                            Rectangle()
                                .fill(RecorderStyle.hairline)
                                .frame(height: 0.75)
                                .padding(.horizontal, 12)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Toggle("实时翻译", isOn: Binding(
                                        get: { model.settings.liveTranslationEnabled },
                                        set: { model.settings.liveTranslationEnabled = $0 }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 12, weight: .medium))
                                    .disabled(!TranslationCompatibility.isFrameworkAvailableOnCurrentOS)

                                    Spacer(minLength: 4)

                                    Picker("译文语言", selection: Binding(
                                        get: { model.settings.translationTargetLanguage },
                                        set: { model.settings.translationTargetLanguage = $0 }
                                    )) {
                                        ForEach(TranslationLanguage.allCases) { target in
                                            Text("→ \(target.label)").tag(target)
                                        }
                                    }
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(width: 102)
                                    .opacity(model.settings.liveTranslationEnabled ? 1 : 0.4)
                                    .disabled(!model.settings.liveTranslationEnabled)
                                }

                                if model.settings.liveTranslationEnabled {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(liveTranslationSupportColor)
                                            .frame(width: 6, height: 6)
                                        Text(liveTranslationSupport.shortHint)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if liveTranslationSupport == .needsDownload {
                                            Button("下载语言包") {
                                                languagePackDownloadRequest = (
                                                    id: UUID(),
                                                    sourceIdentifier: model.transcription.language.rawValue,
                                                    target: model.settings.translationTargetLanguage
                                                )
                                            }
                                            .font(.system(size: 10.5, weight: .medium))
                                            .buttonStyle(.link)
                                        }
                                    }
                                    .help(liveTranslationSupport.detailedHint)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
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

    private var liveBookmarksStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("本次重点标记（\(model.liveBookmarks.count)）", systemImage: "flag.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(RecorderStyle.warn)
                Spacer()
                Text("点击添加备注")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.liveBookmarks) { mark in
                        Button {
                            bookmarkToEdit = .live(mark)
                        } label: {
                            HStack(spacing: 4) {
                                Text(mark.timestamp)
                                    .font(.system(size: 11, weight: .semibold))
                                    .monospacedDigit()
                                if !mark.note.isEmpty {
                                    Text(mark.note)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RecorderStyle.controlSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(RecorderStyle.hairline, lineWidth: 0.75))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var transportFooter: some View {
        let isCapturing = model.isCapturing
        let isPaused = model.phase == .paused
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if model.canTogglePause {
                    Button {
                        model.addLiveBookmark()
                    } label: {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(RecorderStyle.warn)
                            .frame(width: 42, height: 42)
                            .background {
                                Circle()
                                    .fill(RecorderStyle.controlSurface)
                                    .overlay(Circle().strokeBorder(RecorderStyle.controlBorder, lineWidth: 1))
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("k", modifiers: .command)
                    .help("一键打重点标记（⌘K / 全局 ⌃⌥⌘K）")
                    .accessibilityLabel("标记重点")

                    Button(action: model.togglePause) {
                        HStack(spacing: 5) {
                            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text(isPaused ? "继续" : "暂停")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(isPaused ? Color(red: 0.09, green: 0.11, blue: 0.16) : .primary)
                        .frame(width: 84, height: 42)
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
        let items = matches
        return VStack(alignment: .leading, spacing: 0) {
            libraryHeader(count: items.count)
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            if items.isEmpty {
                emptyLibrary
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { match in
                            let recording = match.recording
                            RecordingRow(
                                recording: recording,
                                duration: model.durations[recording.url],
                                hasTranscript: model.hasTranscript(for: recording),
                                hasStems: model.hasStems(for: recording),
                                bookmarkCount: model.bookmarks(for: recording).count,
                                searchQuery: searchTerm,
                                transcriptHits: match.transcriptHits,
                                bookmarkHits: match.bookmarkHits,
                                isLoaded: model.previewURL == recording.url,
                                isPlaying: model.previewURL == recording.url && model.isPlayingPreview,
                                isReady: model.phase == .ready,
                                onPlay: { model.play(recording) },
                                onPlayAt: { time in model.play(recording, at: time) },
                                onTranscribe: {
                                    recordingToTranscribe = recording
                                },
                                onTrim: {
                                    model.stopPreview()
                                    recordingToTrim = recording
                                },
                                menuContent: { recordingActions(recording) }
                            )
                            if match.id != items.last?.id {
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
                    bookmarks: model.bookmarks(for: active),
                    playbackRate: model.playbackRate,
                    playbackRateLabel: model.playbackRateLabel,
                    isCompact: isCompactDock,
                    onTogglePlay: model.togglePlaybackPause,
                    onSkip: model.skipPlayback,
                    onSeek: { model.seekPlayback(to: $0) },
                    onSetRate: model.setPlaybackRate,
                    onAddBookmark: { model.addBookmark(to: active, at: model.playbackTime) },
                    onEditBookmark: { mark in bookmarkToEdit = .saved(active, mark) },
                    onRemoveBookmark: { mark in model.removeBookmark(mark.id, for: active) },
                    onOpenTranscript: { recordingToTranscribe = active },
                    onOpenTrim: {
                        model.stopPreview()
                        recordingToTrim = active
                    },
                    onExpand: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            isPlayerExpanded = true
                        }
                    },
                    onClose: {
                        isPlayerExpanded = false
                        model.stopPreview()
                    }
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
                if model.isImporting {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(model.importStatusText.isEmpty ? "正在导入…" : model.importStatusText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RecorderStyle.pillBackground, in: Capsule())
                }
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
                Button(action: model.openImportPanel) {
                    Image(systemName: "tray.and.arrow.up")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 28)
                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("导入外部音视频文件（⇧⌘I）")
                .accessibilityLabel("导入外部音视频文件")
                .disabled(model.isImporting)

                Button {
                    libraryEdit = .category(nil)
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 28)
                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                TextField("搜索标题、分类或转写内容…  ⌘F", text: $search)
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
                Text("点击左侧「开始录音」或直接拖入外部音视频文件")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                Button("导入音视频文件…", action: model.openImportPanel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .disabled(model.isImporting)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func recordingActions(_ recording: RecorderModel.Recording) -> some View {
        Button("大屏声文同步播放", systemImage: "arrow.up.left.and.arrow.down.right") {
            if model.previewURL != recording.url {
                model.play(recording)
            }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                isPlayerExpanded = true
            }
        }
        .disabled(model.phase != .ready)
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
        if model.hasStems(for: recording) {
            Button("导出独立分轨…", systemImage: "slider.horizontal.2.square.on.square") {
                model.exportStems(for: recording)
            }
            Button("在 Finder 中显示分轨", systemImage: "waveform.path.ecg.rectangle") {
                model.revealStems(for: recording)
            }
            Divider()
        }
        Button("在 Finder 中显示", systemImage: "arrow.up.forward.app") {
            NSWorkspace.shared.activateFileViewerSelecting([recording.url])
        }
        Button("移到废纸篓", systemImage: "trash", role: .destructive) { model.trash(recording) }
            .disabled(model.phase != .ready)
    }

    // MARK: - Drag & Drop Import

    private var dropImportOverlay: some View {
        let targetHint: String = {
            if case let .category(url) = model.libraryFilter {
                return "将提取音轨并导入到分类「\(url.lastPathComponent)」"
            }
            return "支持 M4A / MP3 / WAV / FLAC / MP4 / MOV"
        }()
        return ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            VStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.up")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(RecorderStyle.modeBlue)
                Text("松开导入音视频文件")
                    .font(.system(size: 16, weight: .semibold))
                Text(targetHint)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(RecorderStyle.modeBlue, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(14)
            )
        }
        .allowsHitTesting(false)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        let model = self.model
        let switchToLibrary = isCompactLayout
        Task {
            var urls: [URL] = []
            for provider in matching {
                if let url = await loadDroppedFileURL(from: provider) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            await MainActor.run {
                if switchToLibrary { compactTab = .library }
                model.importMedia(urls: urls)
            }
        }
        return true
    }

    private func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let nsurl = item as? NSURL, let url = nsurl as URL? {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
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

    private var liveTranslationSupportColor: Color {
        switch liveTranslationSupport {
        case .installed: RecorderStyle.ok
        case .needsDownload, .checking: RecorderStyle.modeBlue
        case .unsupported, .sameLanguage, .osUnavailable: RecorderStyle.warn
        }
    }

    private func refreshLiveTranslationSupport() {
        let source = model.transcription.language.rawValue
        let target = model.settings.translationTargetLanguage
        liveTranslationSupport = .checking
        Task {
            let status = await TranslationCompatibility.check(sourceIdentifier: source, target: target)
            await MainActor.run {
                liveTranslationSupport = status
            }
        }
    }
}

// MARK: - Library Recording Row with Hover Quick Actions

private struct RecordingRow<MenuContent: View>: View {
    let recording: RecorderModel.Recording
    let duration: TimeInterval?
    let hasTranscript: Bool
    let hasStems: Bool
    let bookmarkCount: Int
    let searchQuery: String
    let transcriptHits: [RecorderModel.TranscriptSearchHit]
    let bookmarkHits: [RecordingBookmark]
    let isLoaded: Bool
    let isPlaying: Bool
    let isReady: Bool
    let onPlay: () -> Void
    let onPlayAt: (TimeInterval) -> Void
    let onTranscribe: () -> Void
    let onTrim: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                                .truncationMode(.tail)

                            HStack(spacing: 5) {
                                if let duration, duration > 0 {
                                    Text(formatShortClock(duration))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary.opacity(0.68))
                                        .fixedSize()
                                    Text("·").foregroundStyle(.tertiary)
                                }
                                Text(formatCompactDate(recording.date))
                                    .lineLimit(1)
                                    .fixedSize()
                                if let category = recording.category {
                                    Text("·").foregroundStyle(.tertiary)
                                    Text(category.lastPathComponent)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                if bookmarkCount > 0 {
                                    Label("\(bookmarkCount)", systemImage: "flag.fill")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(RecorderStyle.warn)
                                        .fixedSize()
                                        .help("包含 \(bookmarkCount) 处重点标记")
                                }
                                if hasTranscript {
                                    Label("已转写", systemImage: "text.alignleft")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(RecorderStyle.ok)
                                        .fixedSize()
                                }
                                if hasStems {
                                    Label("分轨", systemImage: "waveform.path")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(RecorderStyle.modeBlue)
                                        .fixedSize()
                                        .help("已保留系统内录与麦克风独立分轨，右键可导出")
                                }
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停回听 \(recording.title)" : "回听 \(recording.title)")
                .disabled(!isReady)

                // Trailing ellipsis always anchors row width cleanly; hover buttons float via overlay without reflowing text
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
            .overlay(alignment: .trailing) {
                if isHovered {
                    HStack(spacing: 4) {
                        if #available(macOS 26.0, *) {
                            Button(action: onTranscribe) {
                                Text("转写")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.82))
                                    .padding(.horizontal, 8)
                                    .frame(height: 25)
                                    .background(RecorderStyle.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(RecorderStyle.hairline, lineWidth: 0.75))
                                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(!isReady)
                        }
                        Button(action: onTrim) {
                            Text("裁剪")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.82))
                                .padding(.horizontal, 8)
                                .frame(height: 25)
                                .background(RecorderStyle.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(RecorderStyle.hairline, lineWidth: 0.75))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isReady)
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 32)
                    .padding(.vertical, 6)
                    .background(
                        LinearGradient(
                            colors: [.clear, isLoaded ? RecorderStyle.canvasBackground.opacity(0.92) : RecorderStyle.canvasBackground],
                            startPoint: .leading,
                            endPoint: UnitPoint(x: 0.22, y: 0.5)
                        )
                    )
                    .transition(.opacity)
                }
            }

            // Full-text transcript & bookmark search excerpts (click any hit to jump straight to that timestamp!)
            if !transcriptHits.isEmpty || !bookmarkHits.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bookmarkHits.prefix(2)) { mark in
                        Button {
                            onPlayAt(mark.time)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(RecorderStyle.warn)
                                Text(mark.timestamp)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(RecorderStyle.warn)
                                Text(highlightedSnippet(mark.note, query: searchQuery))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isReady)
                        .help("点击从重点标记 \(mark.timestamp) 播放")
                    }

                    ForEach(transcriptHits) { hit in
                        Button {
                            onPlayAt(hit.cue.start)
                        } label: {
                            HStack(spacing: 6) {
                                Text(formatShortClock(hit.cue.start))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(RecorderStyle.record)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(RecorderStyle.recordSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                if let speaker = hit.cue.speaker {
                                    Text(speaker.label)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(speaker == .me ? RecorderStyle.modeBlue : Color.purple)
                                }
                                Text(highlightedSnippet(hit.cue.text, query: searchQuery))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RecorderStyle.wellSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isReady)
                        .help("点击从 \(formatShortClock(hit.cue.start)) 播放该句")
                    }
                }
                .padding(.leading, 45)
                .padding(.bottom, 8)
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

    private func highlightedSnippet(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard !query.isEmpty else { return attributed }
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].foregroundColor = RecorderStyle.record
            attributed[range].font = .system(size: 11.5, weight: .semibold)
            searchStart = range.upperBound
        }
        return attributed
    }
}

// MARK: - Inline Bottom Waveform Player Dock

private struct InlinePlayerDock: View {
    let recording: RecorderModel.Recording
    let isPlaying: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
    let peaks: [Float]
    let bookmarks: [RecordingBookmark]
    let playbackRate: Double
    let playbackRateLabel: String
    var isCompact: Bool = false
    let onTogglePlay: () -> Void
    let onSkip: (TimeInterval) -> Void
    let onSeek: (TimeInterval) -> Void
    let onSetRate: (Double) -> Void
    let onAddBookmark: () -> Void
    let onEditBookmark: (RecordingBookmark) -> Void
    let onRemoveBookmark: (RecordingBookmark) -> Void
    let onOpenTranscript: () -> Void
    let onOpenTrim: () -> Void
    let onExpand: () -> Void
    let onClose: () -> Void

    private var progress: Double {
        duration > 0 ? min(1, max(0, currentTime / duration)) : 0
    }

    private var isCustomRate: Bool {
        abs(playbackRate - 1.0) > 0.01
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(RecorderStyle.hairline)
                .frame(height: 0.75)

            VStack(spacing: 8) {
                // Row 1: Title (clickable to expand) + compact quick controls (never squeezes the waveform)
                HStack(spacing: 8) {
                    Button(action: onExpand) {
                        HStack(spacing: 5) {
                            Text(recording.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("点击展开大屏播放器与声文同步")

                    HStack(spacing: 5) {
                        Menu {
                            ForEach(RecorderModel.supportedPlaybackRates, id: \.self) { rate in
                                Button {
                                    onSetRate(rate)
                                } label: {
                                    if abs(playbackRate - rate) < 0.01 {
                                        Label(RecorderModel.formatPlaybackRate(rate), systemImage: "checkmark")
                                    } else {
                                        Text(RecorderModel.formatPlaybackRate(rate))
                                    }
                                }
                            }
                        } label: {
                            Text(playbackRateLabel)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isCustomRate ? RecorderStyle.record : .secondary)
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(
                                    isCustomRate ? RecorderStyle.recordSoft : RecorderStyle.pillBackground,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("调整回放倍速")
                        .accessibilityLabel("回放倍速 \(playbackRateLabel)")

                        Button(action: onAddBookmark) {
                            Image(systemName: "flag.badge.ellipsis")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(RecorderStyle.warn)
                                .frame(width: 24, height: 24)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("在当前播放位置添加重点标记")
                        .accessibilityLabel("添加重点标记")

                        if #available(macOS 26.0, *) {
                            Button(action: onOpenTranscript) {
                                Group {
                                    if isCompact {
                                        Image(systemName: "text.bubble")
                                            .font(.system(size: 11, weight: .medium))
                                            .frame(width: 24, height: 24)
                                    } else {
                                        Text("转写")
                                            .font(.system(size: 11, weight: .medium))
                                            .padding(.horizontal, 7)
                                            .frame(height: 24)
                                    }
                                }
                                .foregroundStyle(.secondary)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("查看转写")
                        }

                        Button(action: onOpenTrim) {
                            Group {
                                if isCompact {
                                    Image(systemName: "scissors")
                                        .font(.system(size: 11, weight: .medium))
                                        .frame(width: 24, height: 24)
                                } else {
                                    Text("裁剪")
                                        .font(.system(size: 11, weight: .medium))
                                        .padding(.horizontal, 7)
                                        .frame(height: 24)
                                }
                            }
                            .foregroundStyle(.secondary)
                            .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("裁剪录音")

                        Button(action: onExpand) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(RecorderStyle.pillBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("放大播放器并声文同步查看转写")
                        .accessibilityLabel("放大播放器")

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("收起播放器")
                        .accessibilityLabel("收起播放器")
                    }
                    .fixedSize()
                }

                // Row 2: Transport + full-width interactive waveform scrubber + timecode
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Button { onSkip(-10) } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("快退 10 秒")

                        Button(action: onTogglePlay) {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: isPlaying ? 0 : 1)
                                .frame(width: 30, height: 30)
                                .background(RecorderStyle.record, in: Circle())
                                .shadow(color: RecorderStyle.record.opacity(0.26), radius: 4, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help(isPlaying ? "暂停（空格）" : "播放（空格）")

                        Button { onSkip(10) } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("快进 10 秒")
                    }
                    .fixedSize()

                    GeometryReader { geo in
                        Canvas { context, size in
                            let barCount = max(24, min(110, Int(size.width / 3.5)))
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

                            if duration > 0, !bookmarks.isEmpty {
                                for mark in bookmarks {
                                    let ratio = min(1, max(0, mark.time / duration))
                                    let mx = CGFloat(ratio) * size.width
                                    var pin = Path()
                                    pin.move(to: CGPoint(x: mx, y: 2))
                                    pin.addLine(to: CGPoint(x: mx, y: size.height - 1))
                                    context.stroke(pin, with: .color(RecorderStyle.warn), lineWidth: 1.5)
                                    let dot = CGRect(x: mx - 2.5, y: 0, width: 5, height: 5)
                                    context.fill(Path(ellipseIn: dot), with: .color(RecorderStyle.warn))
                                }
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
                    .frame(minWidth: 60, maxWidth: .infinity)
                    .frame(height: 24)
                    .accessibilityLabel("播放进度波形")
                    .accessibilityValue("\(formatShortClock(currentTime)) / \(formatShortClock(duration))")

                    Text("\(formatShortClock(currentTime)) / \(formatShortClock(duration))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                // Bookmark quick-jump strip when recording has bookmarks
                if !bookmarks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(bookmarks) { mark in
                                Button {
                                    onSeek(mark.time)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "flag.fill")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(RecorderStyle.warn)
                                        Text(mark.timestamp)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .monospacedDigit()
                                        if !mark.note.isEmpty {
                                            Text(mark.note)
                                                .font(.system(size: 10.5))
                                                .lineLimit(1)
                                        }
                                    }
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(RecorderStyle.pillBackground, in: Capsule())
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("编辑备注…") { onEditBookmark(mark) }
                                    Button("删除标记", role: .destructive) { onRemoveBookmark(mark) }
                                }
                                .help("点击跳转至 \(mark.timestamp)，右键可编辑备注或删除")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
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

func formatCompactDate(_ date: Date) -> String {
    let calendar = Calendar.current
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDateInToday(date) {
        return "今天 \(time)"
    }
    if calendar.isDateInYesterday(date) {
        return "昨天 \(time)"
    }
    if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        return "\(month)月\(day)日 \(time)"
    }
    return date.formatted(date: .numeric, time: .omitted)
}

private enum BookmarkEditTarget: Identifiable {
    case live(RecordingBookmark)
    case saved(RecorderModel.Recording, RecordingBookmark)

    var id: UUID { bookmark.id }

    var bookmark: RecordingBookmark {
        switch self {
        case let .live(mark): mark
        case let .saved(_, mark): mark
        }
    }
}

private struct BookmarkNoteSheet: View {
    let target: BookmarkEditTarget
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var noteFocused: Bool
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "flag.fill")
                    .foregroundStyle(RecorderStyle.warn)
                Text("重点标记 · \(target.bookmark.timestamp)")
                    .font(.title3.bold())
                    .monospacedDigit()
            }
            TextField("输入简短备注（如：核心结论、待办事项）", text: $note)
                .textFieldStyle(.roundedBorder)
                .focused($noteFocused)
                .onSubmit(save)
            HStack {
                Button("删除标记", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .recorderProminent()
                    .tint(RecorderStyle.record)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 360)
        .onAppear {
            note = target.bookmark.note
            noteFocused = true
        }
    }

    private func save() {
        onSave(note)
        dismiss()
    }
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
