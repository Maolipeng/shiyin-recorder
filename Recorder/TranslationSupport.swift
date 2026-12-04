import Foundation
import SwiftUI
#if canImport(Translation)
@preconcurrency import Translation
#endif

// MARK: - Supported Translation Target Languages

enum TranslationLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en-US"
    case japanese = "ja-JP"
    case korean = "ko-KR"
    case french = "fr-FR"
    case german = "de-DE"
    case spanish = "es-ES"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .german: "Deutsch"
        case .spanish: "Español"
        }
    }

    var shortLabel: String {
        switch self {
        case .simplifiedChinese: "中文"
        case .english: "英文"
        case .japanese: "日文"
        case .korean: "韩文"
        case .french: "法文"
        case .german: "德文"
        case .spanish: "西文"
        }
    }

    var localeLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }

    /// Compares whether a source transcript language code effectively matches this target language.
    func isSameLanguage(asSourceIdentifier sourceIdentifier: String) -> Bool {
        let normalizedSource = Self.canonicalLanguageCode(for: sourceIdentifier)
        let normalizedTarget = Self.canonicalLanguageCode(for: rawValue)
        return normalizedSource == normalizedTarget
    }

    func isSameLanguage(as source: TranscriptLanguage) -> Bool {
        isSameLanguage(asSourceIdentifier: source.rawValue)
    }

    static func canonicalLanguageCode(for identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.hasPrefix("zh") {
            if lower.contains("hant") || lower.contains("tw") || lower.contains("hk") {
                return "zh-hant"
            }
            return "zh-hans"
        }
        return String(lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(lower))
    }

    static func sourceLocaleLanguage(for identifier: String) -> Locale.Language {
        let lower = identifier.lowercased()
        if lower == "zh-cn" || lower == "zh_cn" {
            return Locale.Language(identifier: "zh-Hans")
        }
        return Locale.Language(identifier: identifier)
    }

    /// Sensible automatic target language when switching source language.
    static func recommendedTarget(for source: TranscriptLanguage) -> TranslationLanguage {
        switch source {
        case .mandarin: .english
        case .english, .japanese: .simplifiedChinese
        }
    }
}

enum TranscriptDisplayMode: String, CaseIterable, Sendable {
    case bilingual
    case original
    case translated

    var label: String {
        switch self {
        case .bilingual: "双语"
        case .original: "原文"
        case .translated: "译文"
        }
    }
}

// MARK: - Cross-OS Compatibility Status

enum TranslationPairSupport: Equatable, Sendable {
    case checking
    case installed
    case needsDownload
    case unsupported
    case sameLanguage
    case osUnavailable

    var isUsable: Bool {
        self == .installed || self == .needsDownload
    }

    var shortHint: String {
        switch self {
        case .checking: "检测中…"
        case .installed: "已就绪（离线）"
        case .needsDownload: "需下载语言包"
        case .unsupported: "暂不支持此语言对"
        case .sameLanguage: "与源语言相同"
        case .osUnavailable: "需 macOS 15+"
        }
    }

    var detailedHint: String {
        switch self {
        case .checking:
            return "正在检测本机离线翻译语言包支持情况…"
        case .installed:
            return "本机已安装该离线语言包，翻译完全在本地运行。"
        case .needsDownload:
            return "当前 Mac 支持该语言对，首次使用将弹出系统离线语言包下载提示。"
        case .unsupported:
            return "当前 macOS 或地区配置暂不支持此语言对的本机离线翻译。"
        case .sameLanguage:
            return "目标语言与源语言一致，请切换其他目标语言。"
        case .osUnavailable:
            return "本机离线翻译需要 macOS 15.0 或更高版本。"
        }
    }
}

enum TranslationCompatibility {
    static var isFrameworkAvailableOnCurrentOS: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return true
        }
        #endif
        return false
    }

    static func check(sourceIdentifier: String, target: TranslationLanguage) async -> TranslationPairSupport {
        if target.isSameLanguage(asSourceIdentifier: sourceIdentifier) {
            return .sameLanguage
        }
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            let availability = LanguageAvailability()
            let source = TranslationLanguage.sourceLocaleLanguage(for: sourceIdentifier)
            let status = await availability.status(from: source, to: target.localeLanguage)
            switch status {
            case .installed: return .installed
            case .supported: return .needsDownload
            case .unsupported: return .unsupported
            @unknown default: return .unsupported
            }
        }
        #endif
        return .osUnavailable
    }
}

// MARK: - Live & Batch Translation Jobs (Sendable)

struct LiveTranslationJob: Sendable {
    let entryID: UUID?
    let text: String
    let isPartial: Bool
}

struct DocumentTranslationTrigger: Equatable, Sendable {
    let id = UUID()
    let sourceIdentifier: String
    let target: TranslationLanguage
    let texts: [String]
}

// MARK: - SwiftUI Compatibility Modifiers (macOS 15+ active, macOS 14 graceful fallback)

extension View {
    /// Runs batch document translation (and triggers native Apple language pack download if needed).
    @ViewBuilder
    func attachDocumentTranslation(
        trigger: DocumentTranslationTrigger?,
        onProgress: @escaping @MainActor (Bool) -> Void,
        onComplete: @escaping @MainActor ([Int: String], TranslationLanguage) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            self.modifier(NativeDocumentTranslationModifier(
                trigger: trigger,
                onProgress: onProgress,
                onComplete: onComplete,
                onError: onError
            ))
        } else {
            self.onChange(of: trigger) { _, newTrigger in
                guard newTrigger != nil else { return }
                onError(TranslationPairSupport.osUnavailable.detailedHint)
            }
        }
        #else
        self
        #endif
    }

    /// Triggers Apple's native offline language pack download sheet for a language pair.
    @ViewBuilder
    func attachLanguagePackDownload(
        request: (id: UUID, sourceIdentifier: String, target: TranslationLanguage)?,
        onComplete: @escaping @MainActor (String?) -> Void
    ) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            self.modifier(NativeLanguagePackDownloadModifier(
                requestID: request?.id,
                sourceIdentifier: request?.sourceIdentifier,
                target: request?.target,
                onComplete: onComplete
            ))
        } else {
            self.onChange(of: request?.id) { _, newID in
                guard newID != nil else { return }
                onComplete(TranslationPairSupport.osUnavailable.detailedHint)
            }
        }
        #else
        self
        #endif
    }

    /// Maintains a live TranslationSession while recording with live transcription + live translation enabled.
    @ViewBuilder
    func attachLiveTranslation(
        isActive: Bool,
        source: TranscriptLanguage,
        target: TranslationLanguage,
        transcription: TranscriptionModel
    ) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            self.modifier(NativeLiveTranslationModifier(
                isActive: isActive,
                source: source,
                target: target,
                transcription: transcription
            ))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct NativeDocumentTranslationModifier: ViewModifier {
    let trigger: DocumentTranslationTrigger?
    let onProgress: @MainActor (Bool) -> Void
    let onComplete: @MainActor ([Int: String], TranslationLanguage) -> Void
    let onError: @MainActor (String) -> Void

    @State private var configuration: TranslationSession.Configuration?
    @State private var activeTrigger: DocumentTranslationTrigger?

    func body(content: Content) -> some View {
        content
            .onChange(of: trigger) { _, newTrigger in
                guard let newTrigger else { return }
                if newTrigger.target.isSameLanguage(asSourceIdentifier: newTrigger.sourceIdentifier) {
                    onError(TranslationPairSupport.sameLanguage.detailedHint)
                    return
                }
                activeTrigger = newTrigger
                let source = TranslationLanguage.sourceLocaleLanguage(for: newTrigger.sourceIdentifier)
                let target = newTrigger.target.localeLanguage
                if configuration?.source == source && configuration?.target == target {
                    configuration?.invalidate()
                } else {
                    configuration = TranslationSession.Configuration(source: source, target: target)
                }
            }
            .translationTask(configuration) { session in
                nonisolated(unsafe) let session = session
                guard let job = await MainActor.run(body: { activeTrigger }) else { return }
                await MainActor.run { onProgress(true) }
                do {
                    try await session.prepareTranslation()
                    var results: [Int: String] = [:]
                    let chunkSize = 40
                    var startIndex = 0
                    while startIndex < job.texts.count {
                        try Task.checkCancellation()
                        let endIndex = min(job.texts.count, startIndex + chunkSize)
                        var requests: [TranslationSession.Request] = []
                        requests.reserveCapacity(endIndex - startIndex)
                        for idx in startIndex..<endIndex {
                            let text = job.texts[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty {
                                requests.append(TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)"))
                            }
                        }
                        if !requests.isEmpty {
                            let responses = try await session.translations(from: requests)
                            for response in responses {
                                if let idStr = response.clientIdentifier, let idx = Int(idStr) {
                                    results[idx] = response.targetText
                                }
                            }
                        }
                        startIndex = endIndex
                    }
                    let finalResults = results
                    await MainActor.run {
                        onProgress(false)
                        onComplete(finalResults, job.target)
                    }
                } catch is CancellationError {
                    await MainActor.run { onProgress(false) }
                } catch {
                    let message = Self.friendlyErrorMessage(error)
                    await MainActor.run {
                        onProgress(false)
                        onError(message)
                    }
                }
            }
    }

    private static func friendlyErrorMessage(_ error: Error) -> String {
        if TranslationError.unsupportedLanguagePairing ~= error
            || TranslationError.unsupportedSourceLanguage ~= error
            || TranslationError.unsupportedTargetLanguage ~= error {
            return "当前 macOS 暂不支持该语言对的本地离线翻译。"
        }
        if #available(macOS 26.0, *), TranslationError.notInstalled ~= error {
            return "尚未完成离线语言包下载，请在弹出提示中允许下载后重试。"
        }
        return "翻译未能完成：\(error.localizedDescription)"
    }
}

@available(macOS 15.0, *)
private struct NativeLanguagePackDownloadModifier: ViewModifier {
    let requestID: UUID?
    let sourceIdentifier: String?
    let target: TranslationLanguage?
    let onComplete: @MainActor (String?) -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: requestID) { _, newID in
                guard newID != nil, let sourceIdentifier, let target else { return }
                let source = TranslationLanguage.sourceLocaleLanguage(for: sourceIdentifier)
                if configuration?.source == source && configuration?.target == target.localeLanguage {
                    configuration?.invalidate()
                } else {
                    configuration = TranslationSession.Configuration(source: source, target: target.localeLanguage)
                }
            }
            .translationTask(configuration) { session in
                nonisolated(unsafe) let session = session
                do {
                    try await session.prepareTranslation()
                    await MainActor.run { onComplete(nil) }
                } catch is CancellationError {
                    await MainActor.run { onComplete(nil) }
                } catch {
                    let msg = error.localizedDescription
                    await MainActor.run { onComplete("语言包准备未完成：\(msg)") }
                }
            }
    }
}

@available(macOS 15.0, *)
private struct NativeLiveTranslationModifier: ViewModifier {
    let isActive: Bool
    let source: TranscriptLanguage
    let target: TranslationLanguage
    let transcription: TranscriptionModel

    @State private var configuration: TranslationSession.Configuration?

    private var shouldRun: Bool {
        isActive && !target.isSameLanguage(as: source)
    }

    func body(content: Content) -> some View {
        content
            .onAppear { syncConfiguration() }
            .onChange(of: shouldRun) { _, _ in syncConfiguration() }
            .onChange(of: source) { _, _ in syncConfiguration() }
            .onChange(of: target) { _, _ in syncConfiguration() }
            .translationTask(configuration) { session in
                nonisolated(unsafe) let session = session
                let stream = await MainActor.run {
                    transcription.beginLiveTranslationStream(targetLanguage: target)
                }
                do {
                    try await session.prepareTranslation()
                    await MainActor.run {
                        transcription.setLiveTranslationStatus("实时翻译中（→ \(target.shortLabel)）")
                    }
                    for await job in stream {
                        if Task.isCancelled { break }
                        let trimmed = job.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        do {
                            let response = try await session.translate(trimmed)
                            let translated = response.targetText
                            await MainActor.run {
                                transcription.applyLiveTranslation(
                                    entryID: job.entryID,
                                    isPartial: job.isPartial,
                                    translatedText: translated
                                )
                            }
                        } catch is CancellationError {
                            break
                        } catch {
                            // Keep stream alive for subsequent lines unless fatal pairing error
                            if TranslationError.unsupportedLanguagePairing ~= error
                                || TranslationError.unsupportedSourceLanguage ~= error
                                || TranslationError.unsupportedTargetLanguage ~= error {
                                await MainActor.run {
                                    transcription.setLiveTranslationStatus("当前系统暂不支持该语言对实时翻译")
                                }
                                break
                            }
                        }
                    }
                } catch is CancellationError {
                    // Normal cancellation when recording stops
                } catch {
                    let msg: String
                    if TranslationError.unsupportedLanguagePairing ~= error
                        || TranslationError.unsupportedSourceLanguage ~= error
                        || TranslationError.unsupportedTargetLanguage ~= error {
                        msg = "当前系统暂不支持该语言对的实时翻译"
                    } else {
                        msg = "实时翻译暂不可用（\(error.localizedDescription)）"
                    }
                    await MainActor.run {
                        transcription.setLiveTranslationStatus(msg)
                    }
                }
            }
    }

    private func syncConfiguration() {
        guard shouldRun else {
            configuration = nil
            return
        }
        let sourceLang = TranslationLanguage.sourceLocaleLanguage(for: source.rawValue)
        let targetLang = target.localeLanguage
        if configuration?.source == sourceLang && configuration?.target == targetLang {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: sourceLang, target: targetLang)
        }
    }
}
#endif
