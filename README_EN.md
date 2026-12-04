# Shiyin Recorder (拾音)

[简体中文](README.md) | **English**

> **Zero-dependency native macOS audio recorder, dual-track mixer, synced transcript player, and on-device transcription & translation studio**  
> Built with **Swift 6.0 · SwiftUI · Core Audio Process Tap · AVFoundation · Accelerate · SpeechAnalyzer · Translation**

[![macOS](https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple&logoColor=white)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1B74F2)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Release](https://img.shields.io/github/v/release/Maolipeng/shiyin-recorder?label=Download&color=E5424E)](https://github.com/Maolipeng/shiyin-recorder/releases/latest)

**Shiyin Recorder (拾音)** is a lightweight, native macOS recording and local transcription workstation. Without installing virtual audio drivers (such as BlackHole or Soundflower) or requesting Screen Recording permission, it captures system audio, per-app audio, and microphone input directly—and delivers **drag-and-drop external audio/video import, dual-track loudness balancing & separate stem export, automatic on-device "Me / Other" speaker labeling, real-time & offline bilingual translation, an expanded audio-synced transcript player, and one-click AI handoff**.

---

## Key Features

### 1. Three Capture Modes, Dual-Track Loudness Balance & Separate Stems
- **System / App Capture (Internal Only)**: Record **all system audio** or isolate a **specific application** (automatically aggregates Helper & XPC child processes for browsers and Electron apps; on macOS 26+, supports Bundle ID process restoration so you can start recording before the app plays sound).
- **Mixed Recording (System + Microphone)**: Records both tracks asynchronously with hardware `HostTime` sample alignment, mixed into 48 kHz stereo M4A through a **soft-knee `tanh` limiter**—keeping single-speaker voice at full `1.0` loudness while smoothly preventing clipping on overlapping peaks.
  - **Auto Loudness Balance & Gain Controls** (`Settings ⌘,`): Optional active-speech RMS auto-balancing between system audio and microphone, plus fine-grained `25%–200%` gain sliders (with dB readouts and one-click reset).
  - **Optional Separate Aligned Stems** (`Settings ⌘,`): Simultaneously writes sample-accurate, `00:00`-aligned `system.m4a` and `microphone.m4a` stems without cluttering your library list. Right-click any dual-track recording to export stems or reveal them in Finder for podcast/video post-production.
- **Microphone Only**: Choose the system default or any external input device, with **4/8+ multi-channel audio interface** support (pre-allocated real-time stereo downmix, zero heap allocations on audio threads) and automatic `AVAudioEngineConfigurationChange` hot-plug recovery.
- **0ms Instant Pause / Resume**: Non-blocking write gating lets you pause and resume mid-session without tearing down audio hardware streams.
- **One-Click Bookmarks**: Drop timestamped markers during recording (`⌘K` / global `⌃⌥⌘K`) or playback, with optional notes. Bookmarks sync across the bottom player, expanded waveform, trim canvas, and transcript—keyed by file `inode` so renaming or moving categories never breaks links.

### 2. Expanded Player, Audio-Synced Transcript Follow & Visual Trimming
- **Inline Bottom Waveform Dock**: Click any recording to reveal a sleek two-row player with **pitch-preserved playback speed (`0.75x / 1x / 1.25x / 1.5x / 2x`)**, Spacebar play/pause, ±10s skip, waveform scrubbing, and bookmark jump pills.
- **Expanded Player & Bi-Directional Audio-Text Sync**: Click the dock title or expand button (or right-click → *Expanded Synced Playback*) to open a full-window acoustic playback & reading stage:
  - **Midnight-Navy High-Density Waveform**: Played progress in coral-red, luminous playhead needle, amber bookmark pins, ±15s transport (±5s with `←`/`→`), speed control, and live bookmarking.
  - **Synchronized Follow-Along Reading**: Automatically scrolls and centers the active sentence as audio plays, complete with an animated waveform indicator and real-time per-sentence progress hairline. Click any sentence to jump straight to that moment in the audio, or toggle between **Synced Follow** and **Free Browse** with a floating *Back to Current Sentence* button.
  - **Inline Transcription**: Trigger on-device transcription directly inside the expanded player for untranscribed recordings and transition seamlessly into synced reading once finished.
- **Non-Destructive Visual Trimmer**: Powered by Accelerate `vDSP_maxmgv`, displays bookmark markers on the waveform (right-click a marker to set In/Out points), supports `MM:SS.cc` precision input, automatic 3-second cut-point preview, and saves trimmed copies without overwriting originals.

### 3. On-Device Private Transcription, Real-Time & Offline Translation, Speaker Labeling & Send to AI
- **100% Local Transcription (macOS 26.0+)**: Powered by Apple's native `SpeechAnalyzer` (`SpeechTranscriber` with `DictationTranscriber` fallback) supporting **Mandarin, English, and Japanese**. Models run entirely on-device—audio never leaves your Mac. Live transcription feeds through a lock-free pre-allocated ring buffer (`LiveAudioTrack`) and persists directly on stop without redundant re-transcription.
- **On-Device Offline & Real-Time Bilingual Translation (macOS 15.0+, Graceful Fallback)**:
  - Powered by Apple's native `Translation` framework targeting **Simplified Chinese, English, Japanese, Korean, French, German, and Spanish**.
  - **Real-Time Translation**: Enable *Live Transcription → Live Translation* to view bilingual live subtitles in both the main workspace and the Mini floating drawer (with 280ms debounced partial-line translation) and persist translations automatically on stop.
  - **Offline Transcript Translation**: One-click batch translation inside both the Expanded Player and Transcript Sheet with instant **`Bilingual | Original | Translated`** switching, bilingual full-text search, and bilingual TXT/SRT/Markdown/AI exports.
  - **Graceful Compatibility**: Uses `LanguageAvailability` to detect per-pair support (*Installed*, *Download Language Pack* via native Apple sheet, or *Unsupported*) and degrades cleanly on macOS 14.x or unsupported language pairs without affecting recording or transcription.
- **Automatic "Me / Other" Speaker Labeling (Enabled by Default)**: Mixed recordings capture a lightweight 100ms dual-track activity profile (or run true per-stem recognition when separate stems are enabled) to automatically label each cue as **Me (Microphone)** or **Other (System Audio)** across the transcript view, search excerpts, TXT/SRT/Markdown exports, and AI prompts. Can be toggled anytime in Settings (`⌘,`).
- **One-Click "Send to AI" & Draggable `.md` Attachment**: Built-in prompt templates (*Structured Markdown* for existing AI threads, *Meeting Minutes*, and *Course Notes*—all enriched with timestamps, bookmarks, bilingual text, and speaker roles) with one-click copy or direct launch into **ChatGPT, Gemini, Claude, DeepSeek, or Kimi**. Drag the **Drag to AI** pill to drop a `.md` file directly into any AI desktop app or browser chat.

### 4. External Media Import, Full-Text Search & Adaptive Window Modes
- **Drag-and-Drop Audio/Video Import (`⇧⌘I`)**: Drop `M4A, MP3, WAV, FLAC, AIFF, CAF, AAC, MP4, MOV, or M4V` files anywhere on the window (or use the upload button) to extract or copy audio tracks straight into your library for playback, trimming, transcription, and AI handoff.
- **Full-Text Transcript & Bookmark Search**: Press `⌘F` to search across **titles, categories, bookmark notes, speaker labels, and every local transcript**. Matching transcripts display highlighted timestamped snippets—click any hit to play that exact sentence.
- **Desktop Dual-Column, Responsive Single-Column, Mini Floating & Menu Bar**:
  - Narrowing the window below `660pt` (down to `380 × 500pt`) automatically shifts into a responsive `[ Record | Live | Library ]` single-column layout with a sticky `42pt` recording bar in the Library tab.
  - **Mini Floating Bar (`⇧⌘M`)**: Smoothly morphs into a `352 × 118pt` always-on-top floating deck (with an optional 2-line live subtitle drawer) without interrupting recording or live transcription.
  - **Menu Bar Residency & System-Wide Hotkeys**: Closing the main window keeps Shiyin resident in the menu bar with a live timer. Built-in Carbon global hotkeys (`⌃⌥⌘R / P / K / M`) work across fullscreen apps with no Accessibility permission required.

---

## Installation

Download the latest Universal build (Apple Silicon & Intel) from [GitHub Releases](https://github.com/Maolipeng/shiyin-recorder/releases/latest):

1. Download `拾音-0.7.0-universal.dmg` (or `.zip`) and drag **拾音.app** into `/Applications`.
2. Because personal builds are currently ad-hoc signed (not Apple-notarized), macOS Gatekeeper may show a warning on first launch. Run this command once in Terminal:
   ```bash
   xattr -cr /Applications/拾音.app
   ```
   Alternatively, open **System Settings → Privacy & Security** and click **Open Anyway**.

### Permissions
- **System Audio Recording** (`NSAudioCaptureUsageDescription`): Required by Core Audio Process Tap to capture system or per-app audio.
- **Microphone** (`NSMicrophoneUsageDescription`): Requested only when recording in *Mixed* or *Microphone Only* mode.

---

## Keyboard Shortcuts

| Shortcut | Scope | Action |
| :--- | :--- | :--- |
| `⌘R` / `⌃⌥⌘R` | In-App / Global | Start / Stop & Save / Cancel Waiting |
| `⇧⌘P` / `⌃⌥⌘P` | In-App / Global | Pause / Resume Recording |
| `⌘K` / `⌃⌥⌘K` | In-App / Global | Add Bookmark While Recording |
| `⇧⌘M` / `⌃⌥⌘M` | In-App / Global | Toggle Full Workspace / Mini Floating Bar |
| `⇧⌘I` | In-App | Import External Audio / Video Files |
| `⌘F` | In-App | Focus Global Search (Titles, Categories, Bookmarks & Transcripts) |
| `⌘,` | In-App | Open Preferences (Loudness Balance, Stems, Speaker Labeling) |
| `Space` | In-App | Play / Pause Preview (or Audition Selection in Trimmer) |
| `←` / `→` | Expanded Player | Skip Backward / Forward 5 Seconds |
| `Esc` | Expanded Player / Sheets | Collapse Expanded Player or Dismiss Sheet |

---

## Architecture

```mermaid
flowchart LR
    subgraph Capture["Real-Time Capture & Import"]
        Tap["CATapDescription\nProcess Tap"] --> CW1["CaptureWriter\nAsync Write + Multi-Ch Downmix"]
        Mic["AVAudioEngine\nMic + Hot-Plug Recovery"] --> CW2["CaptureWriter\nAsync Write + Multi-Ch Downmix"]
        Ext["MediaImport\nExternal Audio/Video Extraction"] --> M4A
    end

    subgraph Post["Mixing, Stems & Local Storage"]
        CW1 --> Mix["RecordingMix\nHostTime Sync + Auto Loudness + Soft Limiter"]
        CW2 --> Mix
        Mix --> M4A["~/Music/拾音/*.m4a"]
        Mix -.-> Stems["Application Support/拾音/Stems\nAligned Stems (Optional)"]
        Mix -.-> Profile["Application Support/拾音/SpeakerProfiles\nDual-Track Speaker Activity"]
    end

    subgraph Speech["On-Device Transcription, Translation & AI Handoff"]
        CW1 -.-> Ring["LiveAudioTrack\nLock-Free Ring Buffer"]
        CW2 -.-> Ring
        Ring --> SA["SpeechAnalyzer\nLive / Offline / Dual-Stem"]
        Profile --> SA
        Stems -.-> SA
        SA --> TR["TranslationSupport\nLive & Offline Translation (macOS 15+)"]
        TR --> JSON["Application Support/拾音/Transcripts\nSpeakers & Bilingual Translations"]
    end

    subgraph UI["SwiftUI Workspace (@Observable)"]
        Model["RecorderModel + RecordingSettings"] --> Full["RecorderView\nDual/Single Column + Player Dock"]
        Model --> Expanded["ExpandedPlayerView\nBig Waveform + Synced Transcript + AI"]
        Model --> Mini["MiniRecorderView\nFloating Always-on-Top Deck"]
        Model --> Trim["RecordingTrimView\nvDSP Waveform Trimmer"]
        Model --> Trans["TranscriptView\nTranscript Sheet + Drag to AI"]
        Model --> Prefs["SettingsView\nNative Preferences (⌘,)"]
    end

    M4A --> Model
    JSON --> Model
```

### Project Layout

```text
.
├── project.yml                         # XcodeGen spec (Recorder app + RecorderTests)
├── README.md                           # Chinese Documentation
├── README_EN.md                        # English Documentation
├── Recorder/
│   ├── RecorderApp.swift               # App lifecycle, MenuBarExtra, Settings scene & quit guard
│   ├── AppSettings.swift               # RecordingSettings & UserDefaults persistence
│   ├── SettingsView.swift              # Native macOS Settings window (⌘,)
│   ├── RecorderModel.swift             # Core state machine, playback, bookmarks, stems, import & search
│   ├── Bookmarks.swift                 # Bookmark model & inode-keyed storage
│   ├── DualTrackStorage.swift          # Aligned StemStore & SpeakerActivityProfile classifier
│   ├── MediaImport.swift               # External audio/video validation & track extraction
│   ├── GlobalHotKeyCenter.swift        # System-wide Carbon RegisterEventHotKey manager
│   ├── AudioSources.swift              # Core Audio process discovery & input device enumeration
│   ├── AudioCapture.swift              # Process Tap capture, mic hot-plug & multi-channel downmix
│   ├── RecordingMix.swift              # HostTime alignment, auto loudness balance, soft limiter & stems
│   ├── LiveAudioFeed.swift             # Lock-free pre-allocated ring buffer for live transcription
│   ├── NativeTranscription.swift       # macOS 26 SpeechAnalyzer wrapper & resampler
│   ├── TranslationSupport.swift        # macOS 15+ Apple Translation live & offline compatibility layer
│   ├── TranscriptionModel.swift        # Live transcript/translation persistence, dual-stem & offline queue
│   ├── TranscriptDocument.swift        # Transcript schema, bilingual text, speakers, sync & AI templates
│   ├── RecorderView.swift              # Main dual/single-column workspace, drop overlay & player dock
│   ├── ExpandedPlayerView.swift        # Full-window waveform player & audio-synced transcript reader
│   ├── MiniRecorderView.swift          # Mini floating deck & Core Animation window morphing
│   ├── RecorderStyle.swift             # Adaptive light/dark palette, midnight-navy hero & waveform
│   ├── RecordingTrimView.swift         # Non-destructive audio trimmer sheet
│   ├── TrimWaveform.swift              # Accelerate vDSP peak extraction & range selection
│   ├── TranscriptView.swift            # Synced transcript sheet, AI menu & live subtitle pane
│   └── Info.plist                      # Bundle metadata & audio usage descriptions
└── RecorderTests/
    └── RecorderCoreTests.swift         # 24 unit tests (mix, balance, stems, speakers, sync, translation, import)
```

---

## Building from Source

### Requirements
- macOS 14.2+ (building the on-device transcription APIs requires Xcode with the macOS 26 SDK)
- Xcode 26+ / Swift 6.0
- Optional: [XcodeGen](https://github.com/yonaskolb/XcodeGen) (regenerate `.xcodeproj` after editing `project.yml` or adding source files)

### Common Commands

```bash
# 1. Regenerate Xcode project after modifying project.yml or adding files
xcodegen generate

# 2. Build Debug
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Debug -derivedDataPath build build

# 3. Run all unit tests (RecorderTests)
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Debug -derivedDataPath build test

# 4. Build Universal (arm64 + x86_64) Release & package DMG
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Release -derivedDataPath build/ReleaseBuild ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" build
mkdir -p dist/staging
cp -R build/ReleaseBuild/Build/Products/Release/Recorder.app "dist/staging/拾音.app"
ln -s /Applications dist/staging/Applications
hdiutil create -volname "拾音" -srcfolder dist/staging -ov -format UDZO "dist/拾音-0.7.0-universal.dmg"
```

---

## Data & Privacy

- **100% Local**: Recordings are saved under `~/Music/拾音/`; transcripts, bookmarks, optional stems, and speaker profiles live locally under `~/Library/Application Support/拾音/`, linked by file `inode` and cleaned up automatically when a recording is trashed.
- **Zero Telemetry**: No backend servers or analytics SDKs. On-device transcription downloads Apple's official speech assets via `AssetInventory` only when you first enable a language; *Send to AI* only copies text or prepares a temporary `.md` file when explicitly triggered by you.
- **Crash & Quit Resilience**: Active captures write to hidden temporary files and atomically move into place on finish; failed mixes fall back to preserving usable individual tracks; quitting during recording or background transcription gracefully finishes or prompts before exit.

---

## License

Released under the [MIT License](https://opensource.org/licenses/MIT). Issues and PRs are welcome!
