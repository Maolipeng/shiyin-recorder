import Foundation
import Observation

struct MixConfiguration: Equatable, Sendable {
    let systemGain: Float
    let microphoneGain: Float
    let autoBalanceLoudness: Bool
    let saveSeparateStems: Bool
    let collectSpeakerProfile: Bool

    static let standard = MixConfiguration(
        systemGain: 1.0,
        microphoneGain: 1.0,
        autoBalanceLoudness: false,
        saveSeparateStems: false,
        collectSpeakerProfile: true
    )
}

@MainActor @Observable
final class RecordingSettings {
    enum Keys {
        static let systemGain = "shiyin.settings.systemGain"
        static let microphoneGain = "shiyin.settings.microphoneGain"
        static let autoBalanceLoudness = "shiyin.settings.autoBalanceLoudness"
        static let saveSeparateStems = "shiyin.settings.saveSeparateStems"
        static let autoLabelDualTrackSpeakers = "shiyin.settings.autoLabelDualTrackSpeakers"
        static let defaultLanguage = "shiyin.settings.defaultLanguage"
        static let liveTranslationEnabled = "shiyin.settings.liveTranslationEnabled"
        static let translationTargetLanguage = "shiyin.settings.translationTargetLanguage"
    }

    static let gainRange: ClosedRange<Double> = 0.25...2.0

    @ObservationIgnored private let defaults: UserDefaults

    /// System audio gain multiplier for mixed recording (default 1.0 = 100%).
    var systemGain: Double {
        didSet {
            let clamped = Self.clampGain(systemGain)
            if clamped != systemGain { systemGain = clamped; return }
            defaults.set(clamped, forKey: Keys.systemGain)
        }
    }

    /// Microphone gain multiplier for mixed recording (default 1.0 = 100%).
    var microphoneGain: Double {
        didSet {
            let clamped = Self.clampGain(microphoneGain)
            if clamped != microphoneGain { microphoneGain = clamped; return }
            defaults.set(clamped, forKey: Keys.microphoneGain)
        }
    }

    /// Automatically match active-speech loudness between system audio and microphone (default false).
    var autoBalanceLoudness: Bool {
        didSet { defaults.set(autoBalanceLoudness, forKey: Keys.autoBalanceLoudness) }
    }

    /// Save sample-aligned system & microphone stems alongside mixed recordings (default false).
    var saveSeparateStems: Bool {
        didSet { defaults.set(saveSeparateStems, forKey: Keys.saveSeparateStems) }
    }

    /// Automatically label "我 / 对方" speakers in transcripts of mixed recordings (default true).
    var autoLabelDualTrackSpeakers: Bool {
        didSet { defaults.set(autoLabelDualTrackSpeakers, forKey: Keys.autoLabelDualTrackSpeakers) }
    }

    /// Persisted preferred transcription language.
    var defaultLanguage: TranscriptLanguage {
        didSet { defaults.set(defaultLanguage.rawValue, forKey: Keys.defaultLanguage) }
    }

    /// Whether to translate live subtitles in real time when live transcription is enabled (default false).
    var liveTranslationEnabled: Bool {
        didSet { defaults.set(liveTranslationEnabled, forKey: Keys.liveTranslationEnabled) }
    }

    /// Preferred target language for real-time and offline transcript translation.
    var translationTargetLanguage: TranslationLanguage {
        didSet { defaults.set(translationTargetLanguage.rawValue, forKey: Keys.translationTargetLanguage) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedSystem = defaults.object(forKey: Keys.systemGain) as? Double ?? 1.0
        let storedMic = defaults.object(forKey: Keys.microphoneGain) as? Double ?? 1.0
        self.systemGain = Self.clampGain(storedSystem)
        self.microphoneGain = Self.clampGain(storedMic)
        self.autoBalanceLoudness = defaults.object(forKey: Keys.autoBalanceLoudness) as? Bool ?? false
        self.saveSeparateStems = defaults.object(forKey: Keys.saveSeparateStems) as? Bool ?? false
        self.autoLabelDualTrackSpeakers = defaults.object(forKey: Keys.autoLabelDualTrackSpeakers) as? Bool ?? true
        if let raw = defaults.string(forKey: Keys.defaultLanguage),
           let lang = TranscriptLanguage(rawValue: raw) {
            self.defaultLanguage = lang
        } else {
            self.defaultLanguage = .mandarin
        }
        self.liveTranslationEnabled = defaults.object(forKey: Keys.liveTranslationEnabled) as? Bool ?? false
        if let rawTarget = defaults.string(forKey: Keys.translationTargetLanguage),
           let target = TranslationLanguage(rawValue: rawTarget) {
            self.translationTargetLanguage = target
        } else {
            self.translationTargetLanguage = .simplifiedChinese
        }
    }

    var mixConfiguration: MixConfiguration {
        MixConfiguration(
            systemGain: Float(systemGain),
            microphoneGain: Float(microphoneGain),
            autoBalanceLoudness: autoBalanceLoudness,
            saveSeparateStems: saveSeparateStems,
            collectSpeakerProfile: autoLabelDualTrackSpeakers
        )
    }

    var hasCustomGainBalance: Bool {
        abs(systemGain - 1.0) > 0.005 || abs(microphoneGain - 1.0) > 0.005
    }

    func resetGainBalance() {
        systemGain = 1.0
        microphoneGain = 1.0
    }

    func resetAll() {
        systemGain = 1.0
        microphoneGain = 1.0
        autoBalanceLoudness = false
        saveSeparateStems = false
        autoLabelDualTrackSpeakers = true
        defaultLanguage = .mandarin
        liveTranslationEnabled = false
        translationTargetLanguage = .simplifiedChinese
    }

    static func clampGain(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(gainRange.upperBound, max(gainRange.lowerBound, value))
    }

    static func formatGainPercent(_ gain: Double) -> String {
        "\(Int((gain * 100).rounded()))%"
    }

    static func formatGainDecibels(_ gain: Double) -> String {
        let clamped = max(0.01, gain)
        let db = 20 * log10(clamped)
        if abs(db) < 0.05 { return "0 dB" }
        return String(format: "%+.1f dB", db)
    }
}
