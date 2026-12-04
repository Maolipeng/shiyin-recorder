import AppKit
import SwiftUI

@MainActor
final class RecorderDelegate: NSObject, NSApplicationDelegate {
    let model = RecorderModel()
    let hotKeys = GlobalHotKeyCenter()
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        hotKeys.register { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleRecording:
                if self.model.canToggle {
                    self.model.toggleRecording()
                } else {
                    self.presentWindow()
                }
            case .togglePause:
                if self.model.canTogglePause {
                    self.model.togglePause()
                }
            case .addBookmark:
                if self.model.isCapturing {
                    self.model.addLiveBookmark()
                }
            case .toggleMiniMode:
                self.model.toggleMiniMode()
                self.presentWindow()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeys.unregister()
    }

    // Keep app resident in the menu bar when the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { presentWindow() }
        return true
    }

    func presentWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "recorder" || $0.canBecomeMain }) {
            existing.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.phase != .ready {
            Task {
                await model.finishBeforeQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        let pending = model.transcription.pendingCount
        if pending > 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "仍有 \(pending) 项后台转写正在进行"
            alert.informativeText = "现在退出「拾音」会中断尚未完成的语音转写任务，已保存的录音文件不会受影响。"
            alert.addButton(withTitle: "继续等待")
            alert.addButton(withTitle: "取消转写并退出")
            if alert.runModal() == .alertSecondButtonReturn {
                model.transcription.cancelAll()
                return .terminateNow
            }
            return .terminateCancel
        }
        return .terminateNow
    }
}

@main
struct RecorderApp: App {
    @NSApplicationDelegateAdaptor(RecorderDelegate.self) private var delegate

    var body: some Scene {
        Window("拾音", id: "recorder") {
            RecorderRootView(model: delegate.model)
        }
        .defaultSize(width: 880, height: 590)
        .windowToolbarStyle(.unified)

        MenuBarExtra {
            MenuBarControlsView(delegate: delegate, model: delegate.model)
        } label: {
            MenuBarStatusLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: delegate.model)
        }
    }
}

private struct MenuBarStatusLabel: View {
    let model: RecorderModel

    var body: some View {
        switch model.phase {
        case .recording:
            HStack(spacing: 4) {
                Image(systemName: "record.circle.fill")
                Text(formatShortClock(model.elapsed))
                    .monospacedDigit()
            }
        case .paused:
            HStack(spacing: 4) {
                Image(systemName: "pause.circle.fill")
                Text(formatShortClock(model.elapsed))
                    .monospacedDigit()
            }
        default:
            Image(systemName: "waveform")
        }
    }
}

private struct MenuBarControlsView: View {
    let delegate: RecorderDelegate
    let model: RecorderModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            Text(menuStatusHeader)
            Divider()

            Button(primaryActionTitle) {
                if model.canToggle {
                    model.toggleRecording()
                } else {
                    openAndActivate()
                }
            }
            .disabled(model.phase == .starting || model.phase == .saving)

            if model.canTogglePause {
                Button(model.phase == .paused ? "继续录音  ⌃⌥⌘P" : "暂停录音  ⌃⌥⌘P") {
                    model.togglePause()
                }
                Button(bookmarkMenuTitle) {
                    model.addLiveBookmark()
                }
            }

            Divider()

            Button(model.isMiniMode ? "展开完整工作台  ⌃⌥⌘M" : "切换 Mini 悬浮模式  ⌃⌥⌘M") {
                model.toggleMiniMode()
                openAndActivate()
            }

            Button("显示主窗口") {
                openAndActivate()
            }

            Button("打开录音文件夹") {
                model.showFolder()
            }

            Button("设置…") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Menu("全局快捷键（任意窗口生效）") {
                Text("开始 / 停止录音：⌃⌥⌘R")
                Text("暂停 / 继续录音：⌃⌥⌘P")
                Text("添加重点标记：⌃⌥⌘K")
                Text("切换 Mini 模式：⌃⌥⌘M")
            }

            Divider()

            Button("退出拾音") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear {
            delegate.openMainWindow = { [openWindow] in
                openWindow(id: "recorder")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func openAndActivate() {
        delegate.openMainWindow = { [openWindow] in
            openWindow(id: "recorder")
            NSApp.activate(ignoringOtherApps: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "recorder" || $0.canBecomeMain }) {
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "recorder")
        }
    }

    private var menuStatusHeader: String {
        switch model.phase {
        case .ready: "就绪 · \(model.captureMode.title)（\(model.activeRouteSummary)）"
        case .waiting: "等待应用播放声音…"
        case .starting: "正在准备录音…"
        case .recording: "录制中 · \(formatShortClock(model.elapsed)) · \(model.captureMode.shortTitle)"
        case .paused: "已暂停 · \(formatShortClock(model.elapsed))"
        case .saving: "正在保存录音…"
        }
    }

    private var primaryActionTitle: String {
        switch model.phase {
        case .ready: "开始录音  ⌃⌥⌘R"
        case .waiting: "取消等待  ⌃⌥⌘R"
        case .starting: "准备中…"
        case .recording, .paused: "停止并保存  ⌃⌥⌘R"
        case .saving: "保存中…"
        }
    }

    private var bookmarkMenuTitle: String {
        let count = model.liveBookmarks.count
        return count > 0 ? "添加重点标记（已标 \(count) 处）  ⌃⌥⌘K" : "添加重点标记  ⌃⌥⌘K"
    }
}
