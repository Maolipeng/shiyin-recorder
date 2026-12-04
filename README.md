# 拾音（Shiyin Recorder）

> **零第三方依赖的原生 macOS 音频内录、混录与本地语音转写工作台**  
> 基于 **Swift 6.0 · SwiftUI · Core Audio Process Tap · AVFoundation · Accelerate · SpeechAnalyzer** 构建

[![macOS](https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple&logoColor=white)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1B74F2)](https://github.com/Maolipeng/shiyin-recorder/releases)
[![Release](https://img.shields.io/github/v/release/Maolipeng/shiyin-recorder?label=Download&color=E5424E)](https://github.com/Maolipeng/shiyin-recorder/releases/latest)

**拾音**是一款专为 macOS 打造的轻量级专业录音工具。无需安装任何虚拟声卡驱动（如 BlackHole / Soundflower），也无需申请屏幕录制权限，即可直接采集系统声音、指定应用音频与麦克风输入，并提供实时波形监测、0ms 瞬时暂停/继续、Mini 悬浮模式、可视化无损原件裁剪与 macOS 26 本地离线语音转写。

---

## 核心特性

### 1. 三种录制模式与精细信号路由
- **纯内录**：支持采集**系统全部声音**，或仅录制**指定应用**（自动归并浏览器 / Electron 应用的 Helper 与 XPC 子进程；macOS 26+ 支持按 Bundle ID 自动恢复采集，应用尚未发声即可先开录）。
- **混合录音**：内录与麦克风双轨独立异步采集，停止后基于硬件 `HostTime` 帧级对齐，通过**软拐点限幅混音引擎（Soft-Knee Limiter）**导出 48 kHz 立体声 M4A——单人发声保持 1.0 满响度，双轨峰值叠加平滑压缩不削波。
- **纯外录（麦克风）**：支持选择系统默认输入或任意外置麦克风，兼容 **4/8+ 通道专业声卡 / 音频接口**（预分配内存实时立体声下混，零堆分配），并监听 `AVAudioEngineConfigurationChange` 应对耳机/蓝牙设备热插拔自动恢复。
- **0ms 瞬时暂停 / 继续**：通过非阻塞写入门控实现录制中途随时暂停与继续，不销毁重建音频通道，适合长会议与课程录制。
- **一键打重点标记（Bookmark）**：录制中（`⌘K` / 全局 `⌃⌥⌘K`）或回听时随时标记关键时间点并添加备注；标记同步呈现在底部回放波形、裁剪画布和转写文稿中，点击直达关键片段，且与录音按 `inode` 绑定，重命名或移动分类不丢失。

### 2. 桌面工作台、响应式单栏、Mini 悬浮与菜单栏常驻
- **午夜蓝声学监测面板**：居中大号等宽计时器、37 柱对称动态声波、双轨实时电平条与 6 秒静音告警，完美适配浅色 Aqua 与深色 Dark Aqua。
- **响应式单栏布局（`< 660pt`）**：窗口最小可缩至 `380 × 500pt` 适配分屏与侧栏停靠，自动切换为顶部 `[ 录制 | 实时字幕 | 资料库 ]` 单栏结构；在资料库页查看历史录音时自动吸顶 `42pt` 午夜蓝紧凑录制条。
- **Mini 悬浮模式（`⇧⌘M`）**：一键从当前窗口位置平滑收拢为 `352 × 118pt` 桌面悬浮控台，**默认置顶**（支持图钉开关）且支持按住背景任意拖动；录制中途自由切换大窗与 Mini 模式**完全不中断录音与实时转写**；开启实时转写时可下拉展开 2 行迷你实时字幕条。
- **菜单栏常驻 + 系统级全局快捷键**：关闭主窗口后自动常驻顶部菜单栏，录制/暂停期间直接显示实时计时；内置免辅助功能权限的系统级全局快捷键（`⌃⌥⌘R / P / K / M`），全屏开会或看 PPT 时亦可盲操录停与打标记。

### 3. 录音资料库、倍速回放与可视化裁剪
- **直接映射本地文件系统**：录音自动保存至 `~/Music/拾音`（兼容旧版 `~/Music/内录` 目录自动无损迁移），一级子文件夹即分类。
- **全局全文检索与整理**：搜索框（`⌘F`）同时检索**标题、分类、标记备注及全部本地转写文稿**，命中转写内容时直接展示带时间码与关键词高亮的摘录，点击即跳至该句回听；支持横向分类筛选胶囊、新建分类、重命名、移动、Finder 定位与移入废纸篓（同步清理转写与标记缓存）。
- **底部内置波形回放条**：点击列表即滑出两行呼吸式回放条，支持 **`0.75x / 1x / 1.25x / 1.5x / 2x` 不变调倍速回听**、空格键播停、±10 秒快进退、波形拖动与重点标记跳转，以及一键直达转写/裁剪。
- **非破坏性裁剪器**：基于 Accelerate `vDSP_maxmgv` 提取波形，画布同步标出重点标记竖线（右键标记可直接设为裁剪起点/终点），支持 `MM:SS.cc` 精确时间编辑、松手自动试听切点 3 秒与空格试听选段，另存裁剪副本不覆盖原录音。

### 4. 本地隐私语音转写（macOS 26.0+）
- 基于 macOS 26 原生 `SpeechAnalyzer`（优先 `SpeechTranscriber`，回退 `DictationTranscriber`），支持**普通话 / 英语 / 日语**，模型本地下载运行，音频不上传云端。
- **实时转写直接落盘**：通过无锁预分配环形缓冲（`LiveAudioTrack`）实时投喂音频，不阻塞写盘；停止录制后直接保存实时时间轴文稿，避免重复离线重转。
- **声文联动与导出**：转写弹窗支持文稿内搜索、一键复制全文、**点击任意时间码跳转同步回听**，支持导出 **TXT** 与自动修正重叠时间轴的 **SRT 字幕**；转写缓存以 `device-inode-creationTime` 为键，重命名或跨分类移动录音后关联不丢失。

---

## 快速安装

前往 [GitHub Releases](https://github.com/Maolipeng/shiyin-recorder/releases/latest) 下载最新的 Universal 安装包（同时支持 Apple Silicon 与 Intel Mac）：

1. 下载 `拾音-x.x.x-universal.dmg`（或 `.zip`），将 **拾音.app** 拖入「应用程序（Applications）」文件夹；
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
| `⌘F` | 应用内 | 聚焦搜索框（搜标题、分类、标记与转写全文） |
| `Space` | 应用内 | 回听播放 / 暂停（裁剪弹窗中为试听选段） |

---

## 系统架构

```mermaid
flowchart LR
    subgraph Capture["实时采集层 (Core Audio / AVAudioEngine)"]
        Tap["CATapDescription\nProcess Tap 内录"] --> CW1["CaptureWriter\n(异步写盘 + 多声道下混)"]
        Mic["AVAudioEngine\n麦克风 + 热插拔恢复"] --> CW2["CaptureWriter\n(异步写盘 + 多声道下混)"]
    end

    subgraph Post["混音与存储"]
        CW1 --> Mix["RecordingMix\nHostTime 对齐 + 软限幅"]
        CW2 --> Mix
        Mix --> M4A["~/Music/拾音/*.m4a"]
    end

    subgraph Speech["本地转写 (macOS 26+)"]
        CW1 -.-> Ring["LiveAudioTrack\n预分配环形缓冲"]
        CW2 -.-> Ring
        Ring --> SA["SpeechAnalyzer\n实时 / 离线转写"]
        SA --> JSON["Application Support/拾音\nTranscripts/*.json"]
    end

    subgraph UI["SwiftUI 工作台 (@Observable)"]
        Model["RecorderModel"] --> Full["RecorderView\n双栏工作台 + 回放条"]
        Model --> Mini["MiniRecorderView\n悬浮置顶控台"]
        Model --> Trim["RecordingTrimView\nvDSP 波形裁剪"]
        Model --> Trans["TranscriptView\n声文联动 + TXT/SRT"]
    end

    M4A --> Model
    JSON --> Model
```

### 目录结构

```text
.
├── project.yml                         # XcodeGen 工程定义（App + RecorderTests）
├── Recorder/
│   ├── RecorderApp.swift               # 应用入口、菜单栏常驻控台与退出收尾/转写提醒
│   ├── RecorderModel.swift             # 主状态机、倍速回放、标记管理与全文转写检索索引
│   ├── Bookmarks.swift                 # 重点标记模型与基于 inode 的持久化存储
│   ├── GlobalHotKeyCenter.swift        # 基于 Carbon RegisterEventHotKey 的全局快捷键中心
│   ├── AudioSources.swift              # Core Audio 进程音频发现与输入设备枚举
│   ├── AudioCapture.swift              # Process Tap 内录、麦克风热插拔与多声道下混写盘
│   ├── RecordingMix.swift              # HostTime 帧级对齐与软限幅流式混音引擎
│   ├── LiveAudioFeed.swift             # 无阻塞预分配环形缓冲（支持任意声道下混）
│   ├── NativeTranscription.swift       # macOS 26 SpeechAnalyzer 封装与重采样序列
│   ├── TranscriptionModel.swift        # 实时转写落盘与可取消的离线转写队列
│   ├── TranscriptDocument.swift        # 转写模型、SRT 导出、inode 键缓存与目录迁移
│   ├── RecorderView.swift              # 主工作台、横向分类胶囊、Hover 操作与内置回放条
│   ├── MiniRecorderView.swift          # Mini 悬浮控台与 Core Animation 窗口变形控制器
│   ├── RecorderStyle.swift             # 浅/深色动态语义色板、午夜蓝画布与对称声波
│   ├── RecordingTrimView.swift         # 非破坏性音频裁剪弹窗
│   ├── TrimWaveform.swift              # Accelerate vDSP 波形峰值提取与交互选区
│   ├── TranscriptView.swift            # 声文联动转写弹窗与实时字幕面板
│   └── Info.plist                      # 应用元信息与音频权限声明
└── RecorderTests/
    └── RecorderCoreTests.swift         # 核心逻辑单元测试（解析/限幅/混音/缓冲/转写）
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

# 3. 运行单元测试（RecorderTests）
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Debug -derivedDataPath build test

# 4. 构建 Universal（arm64 + x86_64）Release 版本并打包 DMG
xcodebuild -project Recorder.xcodeproj -scheme Recorder -configuration Release -derivedDataPath build/ReleaseBuild ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" build
mkdir -p dist/staging
cp -R build/ReleaseBuild/Build/Products/Release/Recorder.app "dist/staging/拾音.app"
ln -s /Applications dist/staging/Applications
hdiutil create -volname "拾音" -srcfolder dist/staging -ov -format UDZO "dist/拾音-0.5.0-universal.dmg"
```

---

## 数据与隐私

- **完全离线**：所有录音文件保存在本机 `~/Music/拾音/`，转写文稿缓存于 `~/Library/Application Support/拾音/Transcripts/`。
- **零网络上报**：应用不连接任何第三方后端或统计服务；本地转写仅在首次启用语言时通过系统 `AssetInventory` 下载 Apple 官方离线语音模型。
- **防数据丢失**：录制中写入隐藏临时文件，结束时原子替换；混音失败自动保留可用单轨兜底；录音中退出应用自动等待封装保存完毕后再退出。

---

## License

本项目以 [MIT License](https://opensource.org/licenses/MIT) 开源，欢迎提 Issue 或 PR。
