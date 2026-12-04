import AppKit
import CoreAudio
import Darwin

struct AudioInputDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let channels: Int
}

struct AudioSource: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleURL: URL?
    let bundleID: String?
    var objects: [AudioObjectID]
    var isPlaying: Bool

    var canStartBeforePlayback: Bool {
        if #available(macOS 26.0, *) { return bundleID != nil }
        return false
    }

    // Browsers and some desktop apps use audio clients inside their own helper bundles.
    func captureBundleIDs() -> [String] {
        guard let bundleID, let bundleURL else { return [] }
        var identifiers: Set<String> = [bundleID]
        for folder in ["Frameworks", "XPCServices", "Helpers"] {
            let directory = bundleURL.appendingPathComponent("Contents").appendingPathComponent(folder)
            guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in entries where ["app", "xpc", "appex"].contains(url.pathExtension) {
                entries.skipDescendants()
                if let identifier = Bundle(url: url)?.bundleIdentifier { identifiers.insert(identifier) }
            }
        }
        return identifiers.sorted()
    }
}

enum CoreAudioProperties {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func read<T>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout T
    ) -> OSStatus {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
    }

    static func processList() throws -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        // The list can grow between the size query and the read.
        for _ in 0..<2 {
            try checkAudio(AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), "读取音频进程列表")
            guard size > 0 else { return [] }
            let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
            var objects = [AudioObjectID](repeating: 0, count: Int(size / stride))
            let status = objects.withUnsafeMutableBytes { bytes in
                AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
            }
            if status == noErr { return Array(objects.prefix(Int(size / stride))) }
            if status != kAudioHardwareBadPropertySizeError { try checkAudio(status, "读取音频进程列表") }
        }
        throw RecordingError("音频应用列表正在变化，请重新刷新。")
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        guard read(system, kAudioHardwarePropertyDefaultInputDevice, into: &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    static func defaultInputDeviceName() -> String? {
        guard let deviceID = defaultInputDeviceID() else { return nil }
        return stringProperty(deviceID, kAudioObjectPropertyName)
    }

    static func inputDevices() -> [AudioInputDevice] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.stride
        var ids = [AudioDeviceID](repeating: 0, count: count)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return [] }
        let actualCount = Int(size) / MemoryLayout<AudioDeviceID>.stride
        var result: [AudioInputDevice] = []
        for id in ids.prefix(actualCount) {
            let channels = inputChannelCount(for: id)
            guard channels > 0,
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(id, kAudioObjectPropertyName) else { continue }
            result.append(AudioInputDevice(id: id, uid: uid, name: name, channels: channels))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func inputDeviceID(forUID uid: String) -> AudioDeviceID? {
        inputDevices().first { $0.uid == uid }?.id
    }

    private static func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let cfString = value?.takeRetainedValue() else { return nil }
        let trimmed = (cfString as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

@MainActor
enum AudioSources {
    static func current(playingOnly: Bool) throws -> [AudioSource] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleURL = Bundle.main.bundleURL.standardizedFileURL
        var sources: [String: AudioSource] = [:]
        if !playingOnly {
            for app in NSWorkspace.shared.runningApplications where app.processIdentifier != ownPID && !app.isTerminated {
                guard let bundleURL = app.bundleURL?.standardizedFileURL,
                      bundleURL.pathExtension == "app", bundleURL != ownBundleURL,
                      outerAppBundle(containing: bundleURL) == bundleURL else { continue }
                let id = bundleURL.path
                sources[id] = AudioSource(id: id, name: app.localizedName ?? displayName(for: bundleURL),
                                          bundleURL: bundleURL, bundleID: app.bundleIdentifier,
                                          objects: [], isPlaying: false)
            }
        }
        for object in try CoreAudioProperties.processList() {
            var pid: pid_t = 0
            guard CoreAudioProperties.read(object, kAudioProcessPropertyPID, into: &pid) == noErr,
                  pid > 0, pid != ownPID else { continue }

            var isRunning: UInt32 = 0
            _ = CoreAudioProperties.read(object, kAudioProcessPropertyIsRunningOutput, into: &isRunning)
            let playing = isRunning != 0
            let app = NSRunningApplication(processIdentifier: pid)
            let executable = executableURL(for: pid)
            let bundleURL = (outerAppBundle(containing: executable) ?? app?.bundleURL)?.standardizedFileURL
            guard bundleURL != ownBundleURL else { continue }
            let id = bundleURL?.path ?? "pid:\(pid)"

            if var source = sources[id] {
                source.objects.append(object)
                source.isPlaying = source.isPlaying || playing
                sources[id] = source
            } else {
                let name = bundleURL.flatMap(displayName(for:)) ?? app?.localizedName
                    ?? executable?.lastPathComponent ?? "音频进程 \(pid)"
                let bundleID = bundleURL.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? app?.bundleIdentifier
                sources[id] = AudioSource(id: id, name: name, bundleURL: bundleURL, bundleID: bundleID,
                                          objects: [object], isPlaying: playing)
            }
        }
        return sources.values.filter { $0.isPlaying || (!playingOnly && $0.bundleURL?.pathExtension == "app") }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func executableURL(for pid: pid_t) -> URL? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let size = path.count
        guard proc_pidpath(pid, &path, UInt32(size)) > 0 else { return nil }
        let bytes = path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self))
    }

    private static func outerAppBundle(containing executable: URL?) -> URL? {
        guard let components = executable?.pathComponents,
              let appIndex = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(components[...appIndex])))
    }

    private static func displayName(for url: URL) -> String {
        if let bundle = Bundle(url: url),
           let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName")
                       ?? bundle.object(forInfoDictionaryKey: "CFBundleName")) as? String {
            return name
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
