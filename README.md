# 拾音（Shiyin Recorder）

**简体中文** | [English](README_EN.md)

> **零第三方依赖的原生 macOS 音频内录、双轨混录、声文同步回放与本地转写翻译工作台**  
> 基于 **Swift 6.0 · SwiftUI · Core Audio Process Tap · AVFoundation · Accelerate · SpeechAnalyzer · Translation** 构建

[![macOS](https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple&logoColor=white)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1B74F2)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Release](https://img.shields.io/github/v/release/Maolipeng/shiyin-recorder?label=Download&color=E5424E)](https://github.com/Maolipeng/shiyin-recorder/releases/latest)

**拾音**是一款专为 macOS 打造的轻量级专业录音与本地转写工具。无需安装任何虚拟声卡驱动（如 BlackHole / Soundflower），也无需申请屏幕录制权限，即可直接采集系统声音、指定应用音频与麦克风输入，并支持**外部音视频拖入转写、双轨响度平衡与分轨保存、本地自动区分「我 / 对方」说话人、实时/离线双语翻译、大屏声文同步跟读以及一键将结构化文稿发给 AI**。

---

## 核心特性

### 1. 三种录制模式、双轨响度平衡与独立分轨
- **纯内录**：支持采集**系统全部声音**，或仅录制**指定应用**（自动归并浏览器 / Electron 应用的 Helper 与 XPC 子进程；macOS 26+ 支持按 Bundle ID 自动恢复采集，应用尚未发声即可先开录）。
- **混合录音（系统 + 麦克风）**：双轨独立异步采集，停止后基于硬件 `HostTime` 帧级对齐，经由**软拐点限幅混音引擎（Soft-Knee Limiter）**导出 48 kHz 立体声 M4A——单人发声保持 1.0 满响度，双轨峰值叠加平滑压缩不削波。
  - **自动平衡双轨响度 & 增益微调**（偏好设置 `⌘,`）：可选开启基于有效语音 RMS 的双轨自动响度对齐，并支持系统声音 / 麦克风 `25% ~ 200%` 精细增益调节（带 dB 读数与一键复原）。
  - **可选同时保留独立分轨**（偏好设置 `⌘,`）：开启后在混音过程中同步写出从 `00:00` 精确对齐的系统内录轨与麦克风轨，不污染资料库列表；右键对应录音即可一键导出分轨或在 Finder 中查看，方便播客与视频剪辑后期精修。
- **纯外录（麦克风）**：支持选择系统默认输入或任意外置麦克风，兼容 **4/8+ 通道专业声卡 / 音频接口**（预分配内存实时立体声下混，零堆分配），并监听 `AVAudioEngineConfigurationChange` 应对耳机/蓝牙设备热插拔自动恢复。
- **0ms 瞬时暂停 / 继续**：通过非阻塞写入门控实现录制中途随时暂停与继续，不销毁重建音频通道。
- **一键打重点标记（Bookmark）**：录制中（`⌘K` / 全局 `⌃⌥⌘K`）或回听时随时标记关键时间点并添加备注；标记同步呈现在底部回放波形、大屏波形、裁剪画布与转写文稿中，按 `inode` 键关联，重命名或移动分类不丢失。

### 2. 大屏放大回放、声文同步跟读与可视化裁剪
- **底部内置波形回放条**：点击列表即滑出两行呼吸式回放条，支持 **`0.75x / 1x / 1.25x / 1.5x / 2x` 不变调倍速回听**、空格播停、±10 秒快进退、波形拖动与重点标记直达。
- **大屏放大播放器 + 声文双向同步**：点击播放条标题或右侧放大图标（或右键「大屏声文同步播放」），即平滑展开为沉浸式回放与阅读界面：
  - **高密度午夜蓝大波形舞台**：珊瑚红已播进度、白光播放指针、琥珀色重点标记针、±15s 快进退（方向键 ±5s）、倍速调节与原地打标记。
  - **声文同步跟读**：播放时文字自动平滑居中跟随高亮当前正在说的句子，附带动态声波指示与句内推进进度条；点击文稿中任意整行句子立刻跳转原声播放；支持「声文同步 / 自由浏览」一键切换与「回到当前句」快捷定位。
  - **原地转写**：未转写的录音可直接在大屏内一键启动本地转写，完成后无缝进入声文同步模式。
- **非破坏性裁剪器**：基于 Accelerate `vDSP_maxmgv` 提取波形，画布同步标出重点标记竖线（右键标记可直接设为裁剪起点/终点），支持 `MM:SS.cc` 精确时间编辑、松手自动试听切点 3 秒与空格试听选段，另存裁剪副本不覆盖原录音。

### 3. 本地隐私语音转写、离线/实时双语翻译、双轨「我 / 对方」标注与「发给 AI」
- **完全离线的本地转写（macOS 26.0+）**：基于 Apple 原生 `SpeechAnalyzer`（优先 `SpeechTranscriber`，回退 `DictationTranscriber`），支持**普通话 / 英语 / 日语**，模型本地下载运行，音频绝不上传云端；实时转写通过无锁预分配环形缓冲（`LiveAudioTrack`）投喂，停止后直接落盘免重复重转。
- **本机离线翻译与实时双语同传（macOS 15.0+，自动兼容降级）**：
  - 基于 Apple 原生 `Translation` 框架，支持译为 **简体中文 / English / 日本語 / 한국어 / Français / Deutsch / Español** 7 种语言；
  - **实时翻译**：开启「实时语音转写 → 实时翻译」后，主工作台实时字幕与 Mini 悬浮窗抽屉均同步逐句展示双语（含 280ms 防抖半句同传），停录后双语时间轴直接落盘；
  - **整篇文稿离线翻译**：在大屏声文同步视图与转写弹窗中均可一键翻译并支持 **`双语 | 原文 | 译文`** 随时切换，双语全文搜索（搜中文可直接命中已翻译的英文录音）与双语导出全打通；
  - **多版本与语言对兼容**：自动通过 `LanguageAvailability` 检测本机语言包状态（已就绪 / 一键拉起系统下载 / 暂不支持此语言对），在 macOS 14.x 或不支持的语言对下优雅降级并给出清晰提示，不影响录音与转写。
- **自动区分「我 / 对方」说话人（默认开启）**：混合录音自动采集轻量 100ms 双轨活动包络（开启分轨保存时直接分轨独立识别合并），自动为每句标注 **`我`（麦克风）** 与 **`对方`（系统声音）**，在文稿视图、全文搜索摘录、TXT/SRT/Markdown 导出及发给 AI 的提示词中全程保留角色（可在偏好设置中按需关闭）。
- **一键「发给 AI」与拖拽 `.md` 附件**：内置「结构化 Markdown（适配已有上下文）」、「会议纪要」与「课程笔记」三套模板（自动附带重点标记、时间码、双语译文与说话人角色），支持一键复制或直接唤起 **ChatGPT / Gemini / Claude / DeepSeek / Kimi**；同时提供「拖给 AI」胶囊，可直接将 `.md` 文稿拖入任意 AI 桌面客户端或网页对话框作为附件。

### 4. 外部音视频导入、资料库检索与多形态窗口
- **拖入外部音视频文件转写与裁剪（`⇧⌘I`）**：支持直接将 `M4A / MP3 / WAV / FLAC / AIFF / CAF / AAC / MP4 / MOV / M4V` 文件拖入主窗口（或通过上传按钮批量选择），自动提取/无损拷贝音轨加入资料库（若处于某分类筛选下则直接归入该分类），立即享受倍速回放、波形裁剪、本地转写与发给 AI。
- **全局全文检索与分类整理**：搜索框（`⌘F`）同时检索**标题、分类、标记备注、说话人及全部本地转写文稿**，命中转写内容直接展示高亮摘录并支持点击即播；录音直接映射 `~/Music/拾音`，一级子文件夹即分类，移入废纸篓时自动联动清理转写、标记、分轨与说话人缓存。
- **桌面双栏 / 响应式单栏 / Mini 悬浮 / 菜单栏常驻**：
  - 窗口缩窄至 `< 660pt` 自动切换为 `[ 录制 | 实时字幕 | 资料库 ]` 单栏结构（最小 `380 × 500pt`），切至资料库时吸顶 `42pt` 紧凑录制条。
  - **Mini 悬浮模式（`⇧⌘M`）**：`352 × 118pt` 置顶控台，录制中途无缝切换不中断，支持展开 2 行迷你实时字幕条。
  - **菜单栏常驻 + 全局快捷键**：关闭主窗口自动常驻菜单栏并实时显示录制时长，免辅助功能权限支持全系统盲操（`⌃⌥⌘R / P / K / M`）。

---

## 快速安装

前往 [GitHub Releases](https://github.com/Maolipeng/shiyin-recorder/releases/latest) 下载最新的 Universal 安装包（同时支持 Apple Silicon 与 Intel Mac）：

1. 下载 `拾音-0.7.0-universal.dmg`（或 `.zip`），将 **拾音.app** 拖入「应用程序（Applications）」文件夹；
2. 由于当前个人版本使用本地临时签名（未经过 Apple Developer ID 公证），首次从网络下载打开若遇到 macOS 拦截提示（“无法验证开发者”或“已损坏”），在终端执行一次以下命令即可正常使用：
   ```bash
   xattr -cr /Applications/拾音.app
   ```
   或在「系统设置 → 隐私与安全性」底部点击「仍要打开」。

### 权限说明
- **系统音频录制权限**（`NSAudioCaptureUsageDescription`）：用于 Core Audio Process Tap 采集系统或指定应用播放的声音。
- **麦克风权限**（`NSMicrophoneUsageDescription`）：仅在开启「混合录音」或「纯外录」时请求。

---

## 快捷键一览

| 快捷键 | 作用域 | 功能 |
| :--- | :--- | :--- |
| `⌘R` / `⌃⌥⌘R` | 应用内 / 全局 | 开始录音 / 停止并保存 / 取消等待 |
| `⇧⌘P` / `⌃⌥⌘P` | 应用内 / 全局 | 暂停录制 / 继续录制 |
| `⌘K` / `⌃⌥⌘K` | 应用内 / 全局 | 录制中一键添加重点标记 |
| `⇧⌘M` / `⌃⌥⌘M` | 应用内 / 全局 | 切换完整工作台 / Mini 悬浮模式 |
| `⇧⌘I` | 应用内 | 导入外部音视频文件 |
| `⌘F` | 应用内 | 聚焦搜索框（搜标题、分类、标记与转写全文） |
| `⌘,` | 应用内 | 打开偏好设置（双轨响度平衡、分轨、说话人标注等） |
| `Space` | 应用内 | 回听播放 / 暂停（裁剪弹窗中为试听选段） |
| `←` / `→` | 大屏播放器 | 快退 / 快进 5 秒 |
| `Esc` | 大屏播放器 / 弹窗 | 收起大屏播放器或关闭弹窗 |

---

## 系统架构

```mermaid
flowchart LR
    subgraph Capture["实时采集与导入层"]
        Tap["CATapDescription\nProcess Tap 内录"] --> CW1["CaptureWriter\n异步写盘 + 多声道下混"]
        Mic["AVAudioEngine\n麦克风 + 热插拔恢复"] --> CW2["CaptureWriter\n异步写盘 + 多声道下混"]
        Ext["MediaImport\n外部音视频拖拽/音轨提取"] --> M4A
    end

    subgraph Post["混音、分轨与本地存储"]
        CW1 --> Mix["RecordingMix\nHostTime 对齐 + 自动响度平衡 + 软限幅"]
        CW2 --> Mix
        Mix --> M4A["~/Music/拾音/*.m4a"]
        Mix -.-> Stems["Application Support/拾音/Stems\n对齐独立分轨 (可选)"]
        Mix -.-> Profile["Application Support/拾音/SpeakerProfiles\n双轨说话人活动包络"]
    end

    subgraph Speech["本地转写、离线翻译与 AI 协同"]
        CW1 -.-> Ring["LiveAudioTrack\n无锁环形缓冲"]
        CW2 -.-> Ring
        Ring --> SA["SpeechAnalyzer\n实时 / 离线 / 双轨分轨转写"]
        Profile --> SA
        Stems -.-> SA
        SA --> TR["TranslationSupport\n实时 / 离线双语翻译 (macOS 15+)"]
        TR --> JSON["Application Support/拾音/Transcripts\n含「我 / 对方」与双语译文"]
    end

    subgraph UI["SwiftUI 工作台 (@Observable)"]
        Model["RecorderModel + RecordingSettings"] --> Full["RecorderView\n双栏/单栏工作台 + 底部波形条"]
        Model --> Expanded["ExpandedPlayerView\n大屏波形 + 声文同步跟读 + 发给 AI"]
        Model --> Mini["MiniRecorderView\n悬浮置顶控台"]
        Model --> Trim["RecordingTrimView\nvDSP 波形裁剪"]
        Model --> Trans["TranscriptView\n转写弹窗 + 拖给 AI"]
        Model --> Prefs["SettingsView\n原生偏好设置 (⌘,)"]
    end

    M4A --> Model
    JSON --> Model
```

### 目录结构

```text
.
├── project.yml                         # XcodeGen 工程定义（App + RecorderTests）
├── README.md                           # 中文说明文档
├── README_EN.md                        # English Documentation
├── Recorder/
│   ├── RecorderApp.swift               # 应用入口、菜单栏常驻、偏好设置场景与退出保护
│   ├── AppSettings.swift               # 偏好设置模型与 UserDefaults 持久化（增益/平衡/分轨/说话人）
│   ├── SettingsView.swift              # 原生 macOS 偏好设置窗口（⌘,）
│   ├── RecorderModel.swift             # 主状态机、倍速回放、标记、分轨导出、导入与全文检索
│   ├── Bookmarks.swift                 # 重点标记模型与基于 inode 的持久化存储
│   ├── DualTrackStorage.swift          # 对齐独立分轨存储（StemStore）与双轨说话人归属引擎
│   ├── MediaImport.swift               # 外部音视频格式校验与音轨提取/转码引擎
│   ├── GlobalHotKeyCenter.swift        # 基于 Carbon RegisterEventHotKey 的系统全局快捷键中心
│   ├── AudioSources.swift              # Core Audio 进程音频发现与输入设备枚举
│   ├── AudioCapture.swift              # Process Tap 内录、麦克风热插拔与多声道下混写盘
│   ├── RecordingMix.swift              # HostTime 帧级对齐、自动响度平衡、软限幅混音与同步分轨
│   ├── LiveAudioFeed.swift             # 无阻塞预分配环形缓冲（支持任意声道下混）
│   ├── NativeTranscription.swift       # macOS 26 SpeechAnalyzer 封装与重采样序列
│   ├── TranslationSupport.swift        # macOS 15+ Apple Translation 离线/实时翻译兼容层
│   ├── TranscriptionModel.swift        # 实时转写/翻译落盘、双轨分轨转写与可取消离线队列
│   ├── TranscriptDocument.swift        # 转写模型、双语译文、说话人标注、声文定位与 AI 模板
│   ├── RecorderView.swift              # 主工作台、响应式单栏、拖拽导入浮层与底部回放条
│   ├── ExpandedPlayerView.swift        # 沉浸式大屏放大播放器与声文同步跟读视图
│   ├── MiniRecorderView.swift          # Mini 悬浮控台与 Core Animation 窗口变形控制器
│   ├── RecorderStyle.swift             # 浅/深色动态语义色板、午夜蓝画布与对称声波
│   ├── RecordingTrimView.swift         # 非破坏性音频裁剪弹窗
│   ├── TrimWaveform.swift              # Accelerate vDSP 波形峰值提取与交互选区
│   ├── TranscriptView.swift            # 声文联动转写弹窗、发给 AI 与实时字幕面板
│   └── Info.plist                      # 应用元信息与音频权限声明
└── RecorderTests/
    └── RecorderCoreTests.swift         # 24 项核心单元测试（混音/平衡/分轨/说话人/声文同步/翻译/导入等）
```

---

## 本地构建与开发

### 环境要求
- macOS 14.2+（编译本地转写 API 需配备包含 macOS 26 SDK 的 Xcode）
- Xcode 26+ / Swift 6.0
- 可选：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（修改 `project.yml` 或增删文件后重新生成 `.xcodeproj`）

### 常用命令

```bash
# 1. 如修改了 project.yml 或新增源文件，重新生成工程
xcodegen generate

# 2. 构建 Debug 版本
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Debug -derivedDataPath build build

# 3. 运行全部单元测试（RecorderTests）
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Debug -derivedDataPath build test

# 4. 构建 Universal（arm64 + x86_64）Release 版本并打包 DMG
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Release -derivedDataPath build/ReleaseBuild ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" build
mkdir -p dist/staging
cp -R build/ReleaseBuild/Build/Products/Release/Recorder.app "dist/staging/拾音.app"
ln -s /Applications dist/staging/Applications
hdiutil create -volname "拾音" -srcfolder dist/staging -ov -format UDZO "dist/拾音-0.7.0-universal.dmg"
```

---

## 数据与隐私

- **完全离线**：所有录音保存在本机 `~/Music/拾音/`；转写、重点标记、独立分轨与说话人档案均保存在本机 `~/Library/Application Support/拾音/`，通过文件 `inode` 绑定，移入废纸篓时自动联动清理。
- **零网络上报**：应用不连接任何第三方后端或统计服务；本地转写仅在首次启用语言时通过系统 `AssetInventory` 下载 Apple 官方离线语音模型；「发给 AI」功能仅在用户主动点击时将文稿复制到剪贴板或生成本地临时 `.md` 文件。
- **防数据丢失**：录制中写入隐藏临时文件，结束时原子替换；混音失败自动保留可用单轨兜底；录音中或后台转写中退出应用均提供收尾与确认保护。

---

## License

本项目以 [MIT License](https://opensource.org/licenses/MIT) 开源，欢迎提 Issue 或 PR。
