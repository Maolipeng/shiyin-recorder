import AppKit
import Combine
import QuartzCore
import SwiftUI

struct RecorderRootView: View {
    @Bindable var model: RecorderModel

    @State private var displayedMiniMode = false
    @State private var isTransitioning = false
    @State private var contentOpacity: Double = 1

    private var miniTranscriptVisible: Bool {
        if #available(macOS 26.0, *) {
            return model.isMiniMode && model.showMiniTranscript && model.transcription.liveEnabled && model.isCapturing
        }
        return false
    }

    private var miniHeight: CGFloat {
        if !miniTranscriptVisible { return 118 }
        return model.settings.liveTranslationEnabled ? 182 : 168
    }

    private var liveTranslationActive: Bool {
        if #available(macOS 26.0, *) {
            return model.isCapturing && model.transcription.liveEnabled && model.settings.liveTranslationEnabled
        }
        return false
    }

    var body: some View {
        ZStack {
            if isTransitioning {
                // Lightweight morph surface so Core Animation resizes at full 60/120fps without SwiftUI relayout jitter.
                if model.isMiniMode {
                    AcousticHeroBackdrop(isRecording: model.phase == .recording, cornerRadius: 14)
                } else {
                    RecorderStyle.canvasBackground
                }
            } else if displayedMiniMode {
                MiniRecorderView(model: model, showSubtitleDrawer: miniTranscriptVisible)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(contentOpacity)
            } else {
                RecorderView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(contentOpacity)
            }
        }
        .background {
            WindowModeConfigurator(
                targetMini: model.isMiniMode,
                isAlwaysOnTop: model.isMiniAlwaysOnTop,
                miniSize: CGSize(width: 352, height: miniHeight),
                onWillTransition: {
                    withAnimation(.easeOut(duration: 0.07)) {
                        contentOpacity = 0
                    }
                    isTransitioning = true
                },
                onDidTransition: { settledMini in
                    displayedMiniMode = settledMini
                    isTransitioning = false
                    contentOpacity = 0
                    withAnimation(.easeOut(duration: 0.14)) {
                        contentOpacity = 1
                    }
                }
            )
            // Global Mini Mode toggle shortcut (⇧⌘M)
            Button("") { model.toggleMiniMode() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onAppear {
            displayedMiniMode = model.isMiniMode
        }
        .attachLiveTranslation(
            isActive: liveTranslationActive,
            source: model.transcription.language,
            target: model.settings.translationTargetLanguage,
            transcription: model.transcription
        )
    }
}

struct MiniRecorderView: View {
    @Bindable var model: RecorderModel
    let showSubtitleDrawer: Bool

    @State private var pulse = false
    private let sourceClock = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var isRecording: Bool { model.phase == .recording }
    private var isPaused: Bool { model.phase == .paused }

    private var latestSubtitle: String {
        let partial = model.transcription.partialLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty { return partial }
        if let last = model.transcription.liveLines.last, !last.isEmpty { return last }
        return model.transcription.liveStatus.isEmpty ? "等待语音输入…" : model.transcription.liveStatus
    }

    private var latestTranslatedSubtitle: String? {
        guard model.settings.liveTranslationEnabled else { return nil }
        let partial = model.transcription.partialLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty {
            let partialTr = model.transcription.partialTranslatedLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !partialTr.isEmpty { return partialTr }
        }
        if let lastTr = model.transcription.liveEntries.last?.translatedText, !lastTr.isEmpty {
            return lastTr
        }
        if !model.transcription.liveTranslationStatus.isEmpty {
            return model.transcription.liveTranslationStatus
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: Status + Route + Controls (Subtitle toggle, Pin, Expand)
            HStack(spacing: 7) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                        .opacity(isRecording && pulse ? 0.32 : 1)
                    Text(statusTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                }

                Rectangle()
                    .fill(.white.opacity(0.22))
                    .frame(width: 1, height: 10)

                Text(model.activeRouteSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if #available(macOS 26.0, *), model.transcription.liveEnabled, model.isCapturing {
                    miniIconButton(
                        systemName: model.showMiniTranscript ? "captions.bubble.fill" : "captions.bubble",
                        active: model.showMiniTranscript,
                        help: model.showMiniTranscript ? "收起迷你实时字幕" : "展开迷你实时字幕"
                    ) {
                        model.toggleMiniTranscript()
                    }
                }

                miniIconButton(
                    systemName: model.isMiniAlwaysOnTop ? "pin.fill" : "pin",
                    active: model.isMiniAlwaysOnTop,
                    help: model.isMiniAlwaysOnTop ? "取消窗口置顶" : "窗口悬浮置顶"
                ) {
                    model.toggleMiniPin()
                }

                miniIconButton(
                    systemName: "arrow.up.left.and.arrow.down.right",
                    active: false,
                    help: "展开完整工作台（⇧⌘M）"
                ) {
                    model.toggleMiniMode()
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 6)

            // Middle main acoustic bar: Timer + Symmetrical Waveform + Transport buttons
            HStack(spacing: 10) {
                Text(formatShortClock(model.elapsed))
                    .font(.system(size: 27, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .tracking(-0.8)
                    .foregroundStyle(.white.opacity(isPaused ? 0.65 : 1))
                    .contentTransition(.numericText())
                    .frame(minWidth: 74, alignment: .leading)
                    .accessibilityLabel("录制时长 \(formatShortClock(model.elapsed))")

                HeroWaveformView(bars: model.waveBars, isRecording: isRecording, barCountLimit: 23)
                    .frame(height: 26)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)

                HStack(spacing: 6) {
                    if model.canTogglePause {
                        Button(action: { model.addLiveBookmark() }) {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.30))
                                .frame(width: 28, height: 28)
                                .background(.white.opacity(0.14), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("k", modifiers: .command)
                        .help(model.liveBookmarks.isEmpty ? "标记重点（⌘K / ⌃⌥⌘K）" : "标记重点（已标 \(model.liveBookmarks.count) 处 · ⌘K）")
                        .accessibilityLabel("标记重点")

                        Button(action: model.togglePause) {
                            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(isPaused ? Color(red: 0.08, green: 0.11, blue: 0.18) : .white)
                                .offset(x: isPaused ? 1 : 0)
                                .frame(width: 30, height: 30)
                                .background(
                                    isPaused ? Color(red: 1, green: 0.74, blue: 0.25) : .white.opacity(0.16),
                                    in: Circle()
                                )
                                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                        .help(isPaused ? "继续录音（⇧⌘P）" : "暂停录音（⇧⌘P）")
                        .accessibilityLabel(isPaused ? "继续录音" : "暂停录音")

                        Button(action: model.toggleRecording) {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(RecorderStyle.record)
                                .frame(width: 11, height: 11)
                                .frame(width: 30, height: 30)
                                .background(.white, in: Circle())
                                .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("r", modifiers: .command)
                        .help("停止并保存（⌘R）")
                        .accessibilityLabel("停止并保存")
                    } else {
                        Button(action: model.toggleRecording) {
                            Image(systemName: model.phase == .waiting ? "xmark" : "record.circle.fill")
                                .font(.system(size: model.phase == .waiting ? 12 : 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(
                                    LinearGradient(
                                        colors: [RecorderStyle.recordTop, RecorderStyle.recordBottom],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    in: Circle()
                                )
                                .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 0.75))
                                .shadow(color: RecorderStyle.recordBottom.opacity(0.35), radius: 6, x: 0, y: 2)
                                .opacity(model.canToggle ? 1 : 0.45)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(!model.canToggle)
                        .help(model.phase == .waiting ? "取消等待（⌘R）" : "开始录音（⌘R）")
                        .accessibilityLabel(model.phase == .waiting ? "取消等待" : "开始录音")
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6)

            Spacer(minLength: 0)

            // Bottom frosted strip: live meters or concise status hint
            VStack(spacing: 0) {
                Rectangle()
                    .fill(.white.opacity(0.11))
                    .frame(height: 0.75)

                if isRecording {
                    HStack(spacing: 10) {
                        if model.captureMode.includesInternal {
                            miniMeter("内录", level: model.level, quiet: model.quiet,
                                      colors: [Color(red: 0.38, green: 0.69, blue: 1), Color(red: 0.65, green: 0.85, blue: 1)])
                        }
                        if model.captureMode.includesMicrophone {
                            miniMeter("麦克风", level: model.microphoneLevel, quiet: model.microphoneQuiet,
                                      colors: [Color(red: 0.36, green: 0.88, blue: 0.60), Color(red: 1, green: 0.56, blue: 0.45)])
                        }
                        if !model.liveBookmarks.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 9))
                                Text("\(model.liveBookmarks.count)")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.30))
                            .fixedSize()
                        }
                    }
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                } else {
                    HStack(spacing: 6) {
                        if let notice = model.notice {
                            Image(systemName: notice.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(notice.isWarning ? RecorderStyle.warn : Color(red: 0.40, green: 0.88, blue: 0.62))
                            Text(notice.message)
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(1)
                        } else {
                            Text(miniFooterHint)
                                .foregroundStyle(.white.opacity(0.66))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(model.canTogglePause ? "⇧⌘P 暂停" : "⌘R 录停")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                }

                if showSubtitleDrawer {
                    Rectangle()
                        .fill(.white.opacity(0.10))
                        .frame(height: 0.75)
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(red: 0.65, green: 0.85, blue: 1))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(latestSubtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(latestTranslatedSubtitle == nil ? 2 : 1)
                            if let translated = latestTranslatedSubtitle {
                                Text(translated)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(red: 0.65, green: 0.85, blue: 1).opacity(0.92))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .frame(height: model.settings.liveTranslationEnabled ? 64 : 50, alignment: .top)
                    .background(.black.opacity(0.18))
                }
            }
            .background(.white.opacity(0.08))
        }
        .background(AcousticHeroBackdrop(isRecording: isRecording, cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear {
            if isRecording {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true }
            }
        }
        .onChange(of: model.phase) { _, newPhase in
            if newPhase == .recording {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true }
            } else {
                pulse = false
            }
        }
        .onReceive(sourceClock) { _ in
            if model.captureMode.includesInternal && model.mode == .application {
                model.refreshSources()
            } else if model.captureMode.includesMicrophone {
                model.refreshMicrophoneName()
            }
        }
    }

    private func miniIconButton(systemName: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Color(red: 0.52, green: 0.78, blue: 1) : .white.opacity(0.72))
                .frame(width: 22, height: 22)
                .background(active ? .white.opacity(0.16) : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func miniMeter(_ title: String, level: Float, quiet: Bool, colors: [Color]) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))
                .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule()
                        .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, geo.size.width * CGFloat(min(1, max(0, level)))))
                        .animation(.linear(duration: 0.06), value: level)
                }
            }
            .frame(height: 5)
            if quiet {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(RecorderStyle.signal)
                    .help("未检测到声音")
            }
        }
    }

    private var statusDotColor: Color {
        switch model.phase {
        case .recording: RecorderStyle.signal
        case .paused: Color(red: 1, green: 0.74, blue: 0.25)
        case .waiting: Color(red: 0.52, green: 0.78, blue: 1)
        default: .white.opacity(0.5)
        }
    }

    private var statusTitle: String {
        switch model.phase {
        case .ready: "就绪"
        case .waiting: "等待声音"
        case .starting: "准备中"
        case .recording: "录制中"
        case .paused: "已暂停"
        case .saving: "保存中"
        }
    }

    private var miniFooterHint: String {
        switch model.phase {
        case .paused: "已暂停 · 点击播放继续或停止保存"
        case .waiting: "应用播放后自动开始"
        case .starting: "正在准备录音通道…"
        case .saving: "正在封装保存 M4A…"
        default: model.canToggle ? "点击右侧按钮开录 · 拖拽移动窗口" : "请先展开窗口选择应用"
        }
    }
}

// MARK: - Smooth Core Animation NSWindow Mode Controller

private struct WindowModeConfigurator: NSViewRepresentable {
    let targetMini: Bool
    let isAlwaysOnTop: Bool
    let miniSize: CGSize
    let onWillTransition: @MainActor () -> Void
    let onDidTransition: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.configureInitialIfNeeded(window: window, isMini: targetMini, isAlwaysOnTop: isAlwaysOnTop, miniSize: miniSize)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.needsUpdate(targetMini: targetMini, isAlwaysOnTop: isAlwaysOnTop, miniSize: miniSize) else {
            return
        }
        let onWill = onWillTransition
        let onDid = onDidTransition
        DispatchQueue.main.async {
            if let window = nsView.window {
                context.coordinator.apply(
                    window: window,
                    targetMini: targetMini,
                    isAlwaysOnTop: isAlwaysOnTop,
                    miniSize: miniSize,
                    onWillTransition: onWill,
                    onDidTransition: onDid
                )
            }
        }
    }

    @MainActor
    final class Coordinator {
        private var savedFullSize: NSSize?
        private var lastMini: Bool?
        private var lastAlwaysOnTop: Bool?
        private var lastMiniSize: CGSize?
        private var transitionID = UUID()
        private var pendingCompletion: (@MainActor (Bool) -> Void)?

        private static let fullMinSize = NSSize(width: 380, height: 500)

        func needsUpdate(targetMini: Bool, isAlwaysOnTop: Bool, miniSize: CGSize) -> Bool {
            lastMini == nil || lastMini != targetMini || (targetMini && (lastAlwaysOnTop != isAlwaysOnTop || lastMiniSize != miniSize))
        }

        func configureInitialIfNeeded(window: NSWindow, isMini: Bool, isAlwaysOnTop: Bool, miniSize: CGSize) {
            guard lastMini == nil else { return }
            lastMini = isMini
            lastAlwaysOnTop = isAlwaysOnTop
            lastMiniSize = miniSize
            if !isMini {
                window.minSize = Self.fullMinSize
            }
        }

        func apply(
            window: NSWindow,
            targetMini: Bool,
            isAlwaysOnTop: Bool,
            miniSize: CGSize,
            onWillTransition: @escaping @MainActor () -> Void,
            onDidTransition: @escaping @MainActor (Bool) -> Void
        ) {
            if lastMini == nil {
                configureInitialIfNeeded(window: window, isMini: targetMini, isAlwaysOnTop: isAlwaysOnTop, miniSize: miniSize)
                return
            }

            let modeChanged = lastMini != targetMini
            let pinChanged = lastAlwaysOnTop != isAlwaysOnTop
            let sizeChanged = lastMiniSize != miniSize

            if modeChanged {
                lastMini = targetMini
                lastAlwaysOnTop = isAlwaysOnTop
                lastMiniSize = miniSize
                if targetMini {
                    transitionToMini(window: window, isAlwaysOnTop: isAlwaysOnTop, miniSize: miniSize,
                                     onWill: onWillTransition, onDid: onDidTransition)
                } else {
                    transitionToFull(window: window, onWill: onWillTransition, onDid: onDidTransition)
                }
            } else if targetMini {
                if pinChanged {
                    lastAlwaysOnTop = isAlwaysOnTop
                    window.level = isAlwaysOnTop ? .floating : .normal
                }
                if sizeChanged {
                    lastMiniSize = miniSize
                    resizeMiniPreservingTopEdge(window: window, to: miniSize)
                }
            }
        }

        private func transitionToMini(
            window: NSWindow,
            isAlwaysOnTop: Bool,
            miniSize: CGSize,
            onWill: @escaping @MainActor () -> Void,
            onDid: @escaping @MainActor (Bool) -> Void
        ) {
            let token = UUID()
            transitionID = token
            pendingCompletion = onDid
            let currentFull = window.frame
            savedFullSize = currentFull.size
            onWill()

            let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            // Collapse smoothly into the top-right corner of the current full window (right where the Mini button lives).
            let rawOrigin = NSPoint(
                x: currentFull.maxX - miniSize.width,
                y: currentFull.maxY - miniSize.height
            )
            let targetFrame = NSRect(
                origin: clampedOrigin(rawOrigin, size: miniSize, in: screenFrame),
                size: miniSize
            )

            // Wait one brief tick so SwiftUI swaps to the lightweight morph backdrop before resizing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self, weak window] in
                guard let self, let window, self.transitionID == token else { return }

                window.toolbar?.isVisible = false
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.styleMask.insert(.fullSizeContentView)
                window.styleMask.remove(.resizable)
                window.isMovableByWindowBackground = true
                window.isOpaque = false
                window.backgroundColor = .clear
                window.hasShadow = true
                self.setTrafficLights(hidden: true, on: window)

                window.minSize = miniSize
                window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                window.level = isAlwaysOnTop ? .floating : .normal

                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    ctx.allowsImplicitAnimation = true
                    window.animator().setFrame(targetFrame, display: true)
                } completionHandler: { [weak self, weak window] in
                    Task { @MainActor in
                        guard let self, let window, self.transitionID == token else { return }
                        window.maxSize = miniSize
                        let finish = self.pendingCompletion
                        self.pendingCompletion = nil
                        finish?(true)
                    }
                }
            }
        }

        private func transitionToFull(
            window: NSWindow,
            onWill: @escaping @MainActor () -> Void,
            onDid: @escaping @MainActor (Bool) -> Void
        ) {
            let token = UUID()
            transitionID = token
            pendingCompletion = onDid
            let currentMini = window.frame
            onWill()

            let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let fullSize = savedFullSize ?? NSSize(width: 880, height: 590)

            // Expand naturally outward from the Mini bar's CURRENT position on screen.
            let targetX = currentMini.midX > screenFrame.midX
                ? currentMini.maxX - fullSize.width
                : currentMini.minX
            let targetY = currentMini.midY >= screenFrame.midY
                ? currentMini.maxY - fullSize.height
                : currentMini.minY
            let restored = NSRect(
                origin: clampedOrigin(NSPoint(x: targetX, y: targetY), size: fullSize, in: screenFrame),
                size: fullSize
            )

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self, weak window] in
                guard let self, let window, self.transitionID == token else { return }

                // Unlock bounds and restore standard window chrome cleanly before smooth frame expansion.
                window.level = .normal
                window.isMovableByWindowBackground = false
                window.minSize = NSSize(width: 200, height: 100)
                window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                window.isOpaque = true
                window.backgroundColor = .windowBackgroundColor
                window.styleMask.remove(.fullSizeContentView)
                window.styleMask.insert(.resizable)
                window.titlebarAppearsTransparent = false
                window.titleVisibility = .visible
                window.toolbar?.isVisible = true
                self.setTrafficLights(hidden: false, on: window)
                // Pin exact starting rect to the Mini bar's current position so toggling chrome never jumps.
                window.setFrame(currentMini, display: false)

                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.24
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    ctx.allowsImplicitAnimation = true
                    window.animator().setFrame(restored, display: true)
                } completionHandler: { [weak self, weak window] in
                    Task { @MainActor in
                        guard let self, let window, self.transitionID == token else { return }
                        window.minSize = Self.fullMinSize
                        let finish = self.pendingCompletion
                        self.pendingCompletion = nil
                        finish?(false)
                    }
                }
            }
        }

        private func resizeMiniPreservingTopEdge(window: NSWindow, to miniSize: CGSize) {
            window.minSize = NSSize(width: miniSize.width, height: min(miniSize.height, window.frame.height))
            window.maxSize = NSSize(width: miniSize.width, height: max(miniSize.height, window.frame.height))
            let current = window.frame
            let newOrigin = NSPoint(x: current.minX, y: current.maxY - miniSize.height)
            let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let target = NSRect(origin: clampedOrigin(newOrigin, size: miniSize, in: screenFrame), size: miniSize)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                window.animator().setFrame(target, display: true)
            } completionHandler: { [weak window] in
                Task { @MainActor in
                    guard let window else { return }
                    window.minSize = miniSize
                    window.maxSize = miniSize
                }
            }
        }

        private func setTrafficLights(hidden: Bool, on window: NSWindow) {
            window.standardWindowButton(.closeButton)?.isHidden = hidden
            window.standardWindowButton(.miniaturizeButton)?.isHidden = hidden
            window.standardWindowButton(.zoomButton)?.isHidden = hidden
        }

        private func clampedOrigin(_ origin: NSPoint, size: CGSize, in bounds: NSRect) -> NSPoint {
            let x = min(max(bounds.minX + 12, origin.x), max(bounds.minX + 12, bounds.maxX - size.width - 12))
            let y = min(max(bounds.minY + 12, origin.y), max(bounds.minY + 12, bounds.maxY - size.height - 12))
            return NSPoint(x: x, y: y)
        }
    }
}
