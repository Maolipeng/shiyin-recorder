import SwiftUI

struct SettingsView: View {
    let model: RecorderModel

    private var settings: RecordingSettings { model.settings }

    var body: some View {
        @Bindable var bindableSettings = settings

        Form {
            Section {
                Toggle("自动平衡双轨响度", isOn: $bindableSettings.autoBalanceLoudness)
                Text("在「混合录音」结束混音时，自动测量系统声音与麦克风的有效语音响度并温和对齐，避免一方声音过小或盖过另一方。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("系统声音增益")
                        Spacer()
                        Text("\(RecordingSettings.formatGainPercent(settings.systemGain))  (\(RecordingSettings.formatGainDecibels(settings.systemGain)))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $bindableSettings.systemGain, in: RecordingSettings.gainRange, step: 0.05)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("麦克风增益")
                        Spacer()
                        Text("\(RecordingSettings.formatGainPercent(settings.microphoneGain))  (\(RecordingSettings.formatGainDecibels(settings.microphoneGain)))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $bindableSettings.microphoneGain, in: RecordingSettings.gainRange, step: 0.05)
                }

                HStack {
                    Spacer()
                    Button("恢复默认平衡（100% / 100%）") {
                        settings.resetGainBalance()
                    }
                    .controlSize(.small)
                    .disabled(!settings.hasCustomGainBalance)
                }

                Toggle("混合录音时同时保留独立分轨", isOn: $bindableSettings.saveSeparateStems)
                Text("额外保存时间轴精确对齐的系统内录轨与麦克风轨，不在资料库中增加条目；右键对应录音可导出分轨或在 Finder 中查看，适合播客与视频后期精修。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("混合录音（系统声音 + 麦克风）")
            }

            Section {
                Toggle("自动区分「我 / 对方」说话人", isOn: $bindableSettings.autoLabelDualTrackSpeakers)
                Text("默认开启。在「混合录音」中依据双轨来源自动标注「我（麦克风）」与「对方（系统声音）」，并在转写文稿、Markdown 导出及「发给 AI」中保留说话人角色。若未戴耳机使用外放产生明显串音，可关闭此项。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("默认转写语言", selection: Binding(
                    get: { settings.defaultLanguage },
                    set: { newValue in
                        settings.defaultLanguage = newValue
                        model.transcription.language = newValue
                    }
                )) {
                    ForEach(TranscriptLanguage.allCases, id: \.self) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
            } header: {
                Text("语音转写")
            }

            Section {
                LabeledContent("录音保存位置") {
                    HStack(spacing: 8) {
                        Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("打开") {
                            model.showFolder()
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent("全局快捷键") {
                    Text("录停 ⌃⌥⌘R · 暂停 ⌃⌥⌘P · 标记 ⌃⌥⌘K · Mini ⌃⌥⌘M")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("恢复全部默认设置") {
                        settings.resetAll()
                        model.transcription.language = settings.defaultLanguage
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("存储与快捷操作")
            }
        }
        .formStyle(.grouped)
        .frame(width: 510, height: 500)
    }
}
