import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import os

struct RecordingError: LocalizedError, Sendable {
    let message: String

    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func checkAudio(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw RecordingError("\(operation)失败（Core Audio \(status)）。") }
}

struct CaptureMetrics: Sendable {
    var peak: Float = 0
    var receivedSignal = false
    var wroteAudio = false
    var firstHostTime: UInt64?
    var writeError: OSStatus = noErr
    var deviceDisconnected = false
}

/// Downmixes multi-channel (>2) audio to stereo using preallocated scratch memory (zero RT allocations).
private final class StereoDownmixScratch {
    static let maxChunkFrames = 8192

    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>
    let listMemory: UnsafeMutableRawPointer
    let clientFormat: AudioStreamBasicDescription

    init(sampleRate: Double) {
        left = .allocate(capacity: Self.maxChunkFrames)
        right = .allocate(capacity: Self.maxChunkFrames)
        left.initialize(repeating: 0, count: Self.maxChunkFrames)
        right.initialize(repeating: 0, count: Self.maxChunkFrames)
        listMemory = UnsafeMutableRawPointer.allocate(
            byteCount: AudioBufferList.sizeInBytes(maximumBuffers: 2),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        clientFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    deinit {
        left.deallocate()
        right.deallocate()
        listMemory.deallocate()
    }

    func prepareBufferList(frames: Int) -> UnsafePointer<AudioBufferList> {
        let byteSize = UInt32(frames * MemoryLayout<Float>.stride)
        let pointer = listMemory.assumingMemoryBound(to: AudioBufferList.self)
        pointer.pointee.mNumberBuffers = 2
        let buffers = UnsafeMutableAudioBufferListPointer(pointer)
        buffers[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteSize, mData: left)
        buffers[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteSize, mData: right)
        return UnsafePointer(pointer)
    }
}

private final class CaptureWriter: @unchecked Sendable {
    private let file: ExtAudioFileRef
    private let bytesPerFrame: UInt32
    private let bufferCount: Int
    private let sourceFormat: AudioStreamBasicDescription
    let clientFormat: AudioStreamBasicDescription
    private let liveTrack: LiveAudioTrack?
    private let downmixScratch: StereoDownmixScratch?
    private let pausedState = OSAllocatedUnfairLock(initialState: false)
    private let metrics = OSAllocatedUnfairLock(initialState: CaptureMetrics())

    init(file: ExtAudioFileRef, sourceFormat: AudioStreamBasicDescription, clientFormat: AudioStreamBasicDescription,
         downmixScratch: StereoDownmixScratch?, liveTrack: LiveAudioTrack?) {
        self.file = file
        self.sourceFormat = sourceFormat
        self.clientFormat = clientFormat
        self.downmixScratch = downmixScratch
        self.liveTrack = liveTrack
        bytesPerFrame = sourceFormat.mBytesPerFrame
        bufferCount = sourceFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            ? Int(sourceFormat.mChannelsPerFrame) : 1
    }

    func setPaused(_ paused: Bool) {
        pausedState.withLock { $0 = paused }
    }

    // Called by the Core Audio I/O thread. ExtAudioFile's ring buffer is preallocated before start.
    func write(_ input: UnsafePointer<AudioBufferList>, hostTime: UInt64, overrideFormat: AudioStreamBasicDescription? = nil) {
        if pausedState.withLock({ $0 }) { return }
        let format = overrideFormat ?? sourceFormat
        let expectedBuffers = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            ? Int(format.mChannelsPerFrame) : 1
        let frameBytes = format.mBytesPerFrame
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard frameBytes > 0, buffers.count == expectedBuffers, let first = buffers.first, first.mData != nil else { return }
        let frames = first.mDataByteSize / frameBytes
        guard frames > 0 else { return }

        var peak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize == first.mDataByteSize else { return }
            let samples = data.assumingMemoryBound(to: Float.self)
            for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride {
                peak = max(peak, abs(samples[index]))
            }
        }

        let status: OSStatus
        if let scratch = downmixScratch, format.mChannelsPerFrame > 2 {
            status = writeDownmixed(buffers: buffers, totalFrames: Int(frames), format: format, scratch: scratch)
        } else {
            status = ExtAudioFileWriteAsync(file, frames, input)
        }

        if status != noErr {
            // Preserve the first write failure for the UI, even if it happens on the last buffer.
            metrics.withLock { if $0.writeError == noErr { $0.writeError = status } }
            return
        }
        liveTrack?.append(buffers, frames: Int(frames), format: format, hostTime: hostTime)
        _ = metrics.withLockIfAvailable { [peak] in
            $0.peak = max($0.peak, peak)
            $0.receivedSignal = $0.receivedSignal || peak > 0.001
            $0.wroteAudio = true
            if $0.firstHostTime == nil { $0.firstHostTime = hostTime }
        }
    }

    private func writeDownmixed(buffers: UnsafeMutableAudioBufferListPointer, totalFrames: Int,
                                format: AudioStreamBasicDescription, scratch: StereoDownmixScratch) -> OSStatus {
        let channels = Int(format.mChannelsPerFrame)
        let isInterleaved = buffers.count == 1
        var offset = 0
        while offset < totalFrames {
            let chunk = min(StereoDownmixScratch.maxChunkFrames, totalFrames - offset)
            for i in 0..<chunk {
                let frame = offset + i
                var leftSum: Float = 0
                var rightSum: Float = 0
                if isInterleaved, let data = buffers[0].mData {
                    let samples = data.assumingMemoryBound(to: Float.self)
                    let base = frame * channels
                    for ch in 0..<channels {
                        if ch & 1 == 0 { leftSum += samples[base + ch] }
                        else { rightSum += samples[base + ch] }
                    }
                } else {
                    for ch in 0..<min(channels, buffers.count) {
                        if let data = buffers[ch].mData {
                            let sample = data.assumingMemoryBound(to: Float.self)[frame]
                            if ch & 1 == 0 { leftSum += sample }
                            else { rightSum += sample }
                        }
                    }
                }
                scratch.left[i] = RecordingMix.softLimit(leftSum)
                scratch.right[i] = RecordingMix.softLimit(rightSum)
            }
            let list = scratch.prepareBufferList(frames: chunk)
            let status = ExtAudioFileWriteAsync(file, UInt32(chunk), list)
            if status != noErr { return status }
            offset += chunk
        }
        return noErr
    }

    func markDeviceDisconnected() {
        metrics.withLock {
            $0.deviceDisconnected = true
            if $0.writeError == noErr { $0.writeError = kAudioHardwareBadDeviceError }
        }
    }

    func readMetrics() -> CaptureMetrics {
        metrics.withLock { state in
            let snapshot = state
            state.peak = 0
            return snapshot
        }
    }
}

struct CaptureResult: Sendable {
    let savedURL: URL?
    let message: String
    let isWarning: Bool
    let stagedStems: StagedStems?
    let speakerProfile: SpeakerActivityProfile?

    init(
        savedURL: URL?,
        message: String,
        isWarning: Bool,
        stagedStems: StagedStems? = nil,
        speakerProfile: SpeakerActivityProfile? = nil
    ) {
        self.savedURL = savedURL
        self.message = message
        self.isWarning = isWarning
        self.stagedStems = stagedStems
        self.speakerProfile = speakerProfile
    }
}

// The model serializes the session lifecycle. Only CaptureWriter is used by the audio callback.
final class AudioCapture: @unchecked Sendable {
    private let destination: URL
    private let temporaryFile: URL
    private let includesInternal: Bool
    private let mixConfiguration: MixConfiguration
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var file: ExtAudioFileRef?
    private var writer: CaptureWriter?
    private var started = false
    private var microphone: MicrophoneCapture?

    private init(destination: URL, includesInternal: Bool, mixConfiguration: MixConfiguration) {
        self.destination = destination
        self.includesInternal = includesInternal
        self.mixConfiguration = mixConfiguration
        temporaryFile = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent).partial.m4a")
    }

    static func start(destination: URL, source: AudioSource?, includesInternal: Bool, includesMicrophone: Bool,
                      microphoneDeviceID: AudioDeviceID? = nil, liveFeed: LiveAudioFeed?,
                      mixConfiguration: MixConfiguration = .standard) throws -> AudioCapture {
        let capture = AudioCapture(destination: destination, includesInternal: includesInternal, mixConfiguration: mixConfiguration)
        do {
            if includesMicrophone {
                capture.microphone = try MicrophoneCapture(
                    beside: destination,
                    deviceID: microphoneDeviceID,
                    liveTrack: liveFeed?.microphone
                )
            }
            if includesInternal { try capture.configure(source: source, liveTrack: liveFeed?.system) }
            return capture
        } catch {
            if let microphone = capture.microphone {
                _ = microphone.close()
                try? FileManager.default.removeItem(at: microphone.url)
            }
            _ = capture.close()
            try? FileManager.default.removeItem(at: capture.temporaryFile)
            throw error
        }
    }

    func metrics() -> CaptureMetrics { writer?.readMetrics() ?? CaptureMetrics() }
    func microphoneMetrics() -> CaptureMetrics? { microphone?.metrics() }

    func setPaused(_ paused: Bool) {
        writer?.setPaused(paused)
        microphone?.setPaused(paused)
    }

    func finish() async -> CaptureResult {
        let microphoneTrack = microphone?.close()
        microphone = nil
        let cleanup = close()
        let internalTrack = CapturedTrack(url: temporaryFile, metrics: cleanup.metrics, status: cleanup.status)
        if let microphoneTrack {
            if !includesInternal { return finishSingle(microphoneTrack, microphoneOnly: true) }
            return await finishMixed(internalTrack, microphoneTrack)
        }
        return finishSingle(internalTrack, microphoneOnly: false)
    }

    private func finishSingle(_ track: CapturedTrack, microphoneOnly: Bool) -> CaptureResult {
        let metrics = track.metrics
        guard metrics.wroteAudio else {
            try? FileManager.default.removeItem(at: track.url)
            var message = microphoneOnly
                ? "没有收到麦克风声音。请检查系统输入设备和麦克风权限。"
                : "没有收到音频。请确认来源正在播放，且已允许系统音频录制。"
            if metrics.deviceDisconnected {
                message = "麦克风设备已断开。请检查输入设备连接后重试。"
            } else if metrics.writeError != noErr {
                message = "写入录音失败（\(metrics.writeError)）。请检查输入设备和存储空间。"
            }
            return CaptureResult(savedURL: nil, message: message, isWarning: true)
        }
        guard track.status == noErr else {
            return CaptureResult(savedURL: nil,
                                 message: "封装录音失败（\(track.status)）。临时文件仍在录音文件夹中。",
                                 isWarning: true)
        }
        do {
            try FileManager.default.moveItem(at: track.url, to: destination)
        } catch {
            return CaptureResult(savedURL: nil,
                                 message: "无法完成保存。临时文件仍在录音文件夹中。\(error.localizedDescription)",
                                 isWarning: true)
        }
        if metrics.deviceDisconnected {
            return CaptureResult(savedURL: destination, message: "麦克风设备已断开，已保存录制完成的部分。", isWarning: true)
        }
        if metrics.writeError != noErr {
            return CaptureResult(savedURL: destination, message: "录制中断，已保存完成写入的部分。", isWarning: true)
        }
        if !metrics.receivedSignal {
            return CaptureResult(savedURL: destination, message: "已保存，但没有检测到可听见的声音。", isWarning: true)
        }
        return CaptureResult(savedURL: destination, message: "录音已保存。", isWarning: false)
    }

    private func finishMixed(_ system: CapturedTrack, _ microphone: CapturedTrack) async -> CaptureResult {
        let tracks = [(system, "内录"), (microphone, "麦克风")]
        for (track, _) in tracks where !track.metrics.wroteAudio && track.status == noErr {
            try? FileManager.default.removeItem(at: track.url)
        }
        let available = tracks.filter { $0.0.isUsable }
        guard let first = available.first else {
            return CaptureResult(savedURL: nil, message: "没有可保存的音频。请检查输入设备和录音权限。", isWarning: true)
        }
        var mixOutput: MixOutput?
        do {
            if available.count == 2 {
                mixOutput = try await RecordingMix.save(
                    system: system,
                    microphone: microphone,
                    destination: destination,
                    configuration: mixConfiguration
                )
                for (track, _) in available { try? FileManager.default.removeItem(at: track.url) }
            } else {
                try FileManager.default.moveItem(at: first.0.url, to: destination)
            }
        } catch {
            var saved: URL?
            for (track, label) in available {
                let name = destination.deletingPathExtension().lastPathComponent
                let fallbackName = name.range(of: " · ", options: .backwards).map { split in
                    "\(name[..<split.lowerBound])（\(label)）\(name[split.lowerBound...])"
                } ?? "\(name)（\(label)）"
                let fallback = destination.deletingLastPathComponent().appendingPathComponent("\(fallbackName).m4a")
                if (try? FileManager.default.moveItem(at: track.url, to: fallback)) != nil { saved = saved ?? fallback }
            }
            return CaptureResult(savedURL: saved, message: saved == nil
                ? "混音保存失败，临时音轨仍在录音文件夹中。"
                : "混音未完成，已保留可用的单独音轨。", isWarning: true)
        }
        let stems = mixOutput?.stagedStems
        let profile = mixOutput?.speakerProfile
        if available.count == 1 {
            return CaptureResult(savedURL: destination, message: "只收到\(first.1)音轨，已保存这一路录音。", isWarning: true)
        }
        if microphone.metrics.deviceDisconnected {
            return CaptureResult(savedURL: destination, message: "麦克风设备中途断开，已保存录制完成的混音。", isWarning: true, stagedStems: stems, speakerProfile: profile)
        }
        if tracks.contains(where: { $0.0.metrics.writeError != noErr }) {
            return CaptureResult(savedURL: destination, message: "部分写入中断，已保存可用的录音。", isWarning: true, stagedStems: stems, speakerProfile: profile)
        }
        if !microphone.metrics.receivedSignal {
            return CaptureResult(savedURL: destination, message: "已保存。麦克风没有检测到可听见的声音。", isWarning: true, stagedStems: stems, speakerProfile: profile)
        }
        if !system.metrics.receivedSignal {
            return CaptureResult(savedURL: destination, message: "已保存。内录没有检测到可听见的声音。", isWarning: true, stagedStems: stems, speakerProfile: profile)
        }
        let stemSuffix = stems != nil ? "（已保留独立分轨）" : ""
        return CaptureResult(savedURL: destination, message: "已保存内录与麦克风混音\(stemSuffix)。", isWarning: false, stagedStems: stems, speakerProfile: profile)
    }

    private func configure(source: AudioSource?, liveTrack: LiveAudioTrack?) throws {
        let description: CATapDescription
        if let source {
            description = CATapDescription(stereoMixdownOfProcesses: source.objects)
            if #available(macOS 26.0, *) {
                description.bundleIDs = source.captureBundleIDs()
                description.isProcessRestoreEnabled = !description.bundleIDs.isEmpty
            }
        } else {
            let ownProcess = CoreAudioProperties.processObject(for: ProcessInfo.processInfo.processIdentifier)
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        }
        description.name = "拾音 · 音频采集"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try checkAudio(AudioHardwareCreateProcessTap(description, &tap), "建立音频采集")

        let properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: "拾音 · 采集设备",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
        ]
        try checkAudio(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device), "连接音频采集设备")
        try waitForDevice()

        var inputFormat = AudioStreamBasicDescription()
        try checkAudio(CoreAudioProperties.read(tap, kAudioTapPropertyFormat, into: &inputFormat), "读取采集格式")
        guard inputFormat.mFormatID == kAudioFormatLinearPCM,
              inputFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              inputFormat.mBitsPerChannel == 32, inputFormat.mBytesPerFrame > 0,
              inputFormat.mSampleRate > 0, inputFormat.mChannelsPerFrame >= 1 else {
            throw RecordingError("当前输出设备的音频格式无法采集。")
        }

        let downmixScratch = inputFormat.mChannelsPerFrame > 2
            ? StereoDownmixScratch(sampleRate: inputFormat.mSampleRate)
            : nil
        var clientFormat = downmixScratch?.clientFormat ?? inputFormat
        let audioFile = try createCaptureFile(at: temporaryFile, clientFormat: &clientFormat)
        file = audioFile
        let writer = CaptureWriter(
            file: audioFile,
            sourceFormat: inputFormat,
            clientFormat: clientFormat,
            downmixScratch: downmixScratch,
            liveTrack: liveTrack
        )
        self.writer = writer
        try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil) { now, input, inputTime, _, _ in
            let hostTime = inputTime.pointee.mFlags.contains(.hostTimeValid) ? inputTime.pointee.mHostTime : now.pointee.mHostTime
            writer.write(input, hostTime: hostTime)
        }, "建立录音通道")
        guard let ioProc else { throw RecordingError("未能建立录音通道。") }
        let status = AudioDeviceStart(device, ioProc)
        guard status == noErr else {
            throw RecordingError("无法开始录音（Core Audio \(status)）。请检查系统音频录制权限。")
        }
        started = true
    }

    private func waitForDevice() throws {
        for _ in 0..<40 {
            var alive: UInt32 = 0
            let status = CoreAudioProperties.read(device, kAudioDevicePropertyDeviceIsAlive, into: &alive)
            if status == noErr && alive != 0 { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw RecordingError("系统音频采集设备没有就绪，请重试。")
    }

    private func close() -> (metrics: CaptureMetrics, status: OSStatus) {
        if let ioProc {
            if started { AudioDeviceStop(device, ioProc) }
            AudioDeviceDestroyIOProcID(device, ioProc)
            self.ioProc = nil
        }
        started = false
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
        let metrics = self.metrics()
        writer = nil
        let status = file.map(ExtAudioFileDispose) ?? noErr
        file = nil
        return (metrics, status)
    }
}

struct CapturedTrack: Sendable {
    let url: URL
    let metrics: CaptureMetrics
    let status: OSStatus

    var isUsable: Bool { status == noErr && metrics.wroteAudio }
}

private func createCaptureFile(at url: URL, clientFormat: inout AudioStreamBasicDescription) throws -> ExtAudioFileRef {
    var outputFormat = AudioStreamBasicDescription()
    outputFormat.mSampleRate = 48_000
    outputFormat.mFormatID = kAudioFormatMPEG4AAC
    outputFormat.mChannelsPerFrame = min(2, max(1, clientFormat.mChannelsPerFrame))
    var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    try checkAudio(AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &formatSize, &outputFormat), "配置 M4A 编码")
    var candidate: ExtAudioFileRef?
    try checkAudio(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileM4AType, &outputFormat, nil, 0, &candidate), "创建录音文件")
    guard let file = candidate else { throw RecordingError("未能创建录音文件。") }
    do {
        try checkAudio(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, formatSize, &clientFormat), "配置音频转换")
        try checkAudio(ExtAudioFileWriteAsync(file, 0, nil), "准备录音文件")
        return file
    } catch {
        ExtAudioFileDispose(file)
        try? FileManager.default.removeItem(at: url)
        throw error
    }
}

private final class MicrophoneCapture: @unchecked Sendable {
    let url: URL
    private let engine: AVAudioEngine
    private let input: AVAudioInputNode
    private let file: ExtAudioFileRef
    private let writer: CaptureWriter
    private let targetFormat: AVAudioFormat
    private let preferredDeviceID: AudioDeviceID?
    private let recoveryQueue = DispatchQueue(label: "local.recorder-self.mic-recovery")
    private var configObserver: NSObjectProtocol?
    private var isClosed = false

    init(beside destination: URL, deviceID: AudioDeviceID?, liveTrack: LiveAudioTrack?) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if var chosen = deviceID, let audioUnit = input.audioUnit {
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &chosen,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else {
                throw RecordingError("无法切换到所选麦克风设备（Core Audio \(status)）。请检查连接状态。")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount >= 1, format.commonFormat == .pcmFormatFloat32 else {
            throw RecordingError("当前麦克风不可用。请在系统设置的「声音 → 输入」里检查设备。")
        }
        let url = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mic.m4a")
        let sourceDescription = format.streamDescription.pointee
        let downmixScratch = sourceDescription.mChannelsPerFrame > 2
            ? StereoDownmixScratch(sampleRate: sourceDescription.mSampleRate)
            : nil
        var clientDescription = downmixScratch?.clientFormat ?? sourceDescription
        let file = try createCaptureFile(at: url, clientFormat: &clientDescription)
        guard let targetFormat = AVAudioFormat(streamDescription: &clientDescription) else {
            ExtAudioFileDispose(file)
            try? FileManager.default.removeItem(at: url)
            throw RecordingError("无法配置麦克风音频格式。")
        }
        let writer = CaptureWriter(
            file: file,
            sourceFormat: sourceDescription,
            clientFormat: clientDescription,
            downmixScratch: downmixScratch,
            liveTrack: liveTrack
        )
        self.engine = engine
        self.input = input
        self.url = url
        self.file = file
        self.writer = writer
        self.targetFormat = targetFormat
        self.preferredDeviceID = deviceID

        installTap(using: format)
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            ExtAudioFileDispose(file)
            try? FileManager.default.removeItem(at: url)
            throw RecordingError("无法启动麦克风。\(error.localizedDescription)")
        }

        // Observe audio route/device hot-plug changes and attempt transparent recovery.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    private func installTap(using inputFormat: AVAudioFormat) {
        let writer = self.writer
        let targetFormat = self.targetFormat
        let needsConversion = inputFormat.sampleRate != targetFormat.sampleRate
            || (inputFormat.channelCount != targetFormat.channelCount && inputFormat.channelCount <= 2)
        let converter = needsConversion ? AVAudioConverter(from: inputFormat, to: targetFormat) : nil
        let targetASBD = targetFormat.streamDescription.pointee

        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            let hostTime = time.isHostTimeValid ? time.hostTime : mach_absolute_time()
            if let converter {
                let ratio = targetFormat.sampleRate / max(1, buffer.format.sampleRate)
                let capacity = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 64))
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
                var consumed = false
                var convertError: NSError?
                converter.convert(to: converted, error: &convertError) { _, outStatus in
                    if consumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if convertError == nil, converted.frameLength > 0 {
                    writer.write(converted.audioBufferList, hostTime: hostTime, overrideFormat: targetASBD)
                }
            } else {
                writer.write(buffer.audioBufferList, hostTime: hostTime)
            }
        }
    }

    private func handleConfigurationChange() {
        recoveryQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.input.removeTap(onBus: 0)
            // If user explicitly picked a device that disappeared, stop cleanly instead of silently switching.
            if let preferred = self.preferredDeviceID,
               !CoreAudioProperties.inputDevices().contains(where: { $0.id == preferred }) {
                self.writer.markDeviceDisconnected()
                return
            }
            let updatedFormat = self.input.outputFormat(forBus: 0)
            guard updatedFormat.sampleRate > 0, updatedFormat.channelCount >= 1,
                  updatedFormat.commonFormat == .pcmFormatFloat32 else {
                self.writer.markDeviceDisconnected()
                return
            }
            self.installTap(using: updatedFormat)
            do {
                try self.engine.start()
            } catch {
                self.input.removeTap(onBus: 0)
                self.writer.markDeviceDisconnected()
            }
        }
    }

    func metrics() -> CaptureMetrics { writer.readMetrics() }

    func setPaused(_ paused: Bool) {
        writer.setPaused(paused)
    }

    func close() -> CapturedTrack {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        let wasRunning: Bool = recoveryQueue.sync {
            isClosed = true
            let running = engine.isRunning
            engine.stop()
            input.removeTap(onBus: 0)
            return running
        }
        var metrics = writer.readMetrics()
        if !wasRunning && metrics.writeError == noErr {
            metrics.deviceDisconnected = true
            metrics.writeError = kAudioHardwareUnspecifiedError
        }
        return CapturedTrack(url: url, metrics: metrics, status: ExtAudioFileDispose(file))
    }
}
