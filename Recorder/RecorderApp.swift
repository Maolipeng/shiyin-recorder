import AppKit
import SwiftUI

@MainActor
final class RecorderDelegate: NSObject, NSApplicationDelegate {
    let model = RecorderModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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
    }
}
