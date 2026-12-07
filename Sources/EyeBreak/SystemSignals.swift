import AppKit
import CoreAudio
import CoreMediaIO
import CoreGraphics
import EyeBreakCore

/// Reads what the Mac is doing. None of this needs a permission prompt:
/// CoreAudio/CoreMediaIO report whether devices are running, CGEventSource reports idle time,
/// and the window list gives window owners and sizes (titles would need Screen Recording; we don't use them).
enum SystemSignals {

    /// Reads the signals once. To stay cheap (this runs every second) it only asks CoreAudio about
    /// recording when some microphone is on, only asks about playback for meeting apps and the
    /// front app, and only reads the window list when full screen could matter.
    static func read() -> Signals {
        var s = Signals()
        s.idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        s.keyIdleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        s.screenLocked = isScreenLocked()
        s.micInUse = anyInputDeviceRunning()
        s.cameraInUse = anyCameraRunning()
        if s.cameraInUse {
            s.runningApps = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        }
        let front = NSWorkspace.shared.frontmostApplication
        let frontID = front?.bundleIdentifier
        s.audioClients = audioClients(checkInput: s.micInUse) { id in
            Settings.meetingApps.contains { bundle(id, belongsTo: $0) } || (frontID.map { bundle(id, belongsTo: $0) } ?? false)
        }
        if let front {
            let id = frontID ?? ""
            s.frontmostBundleID = frontID
            s.frontmostName = front.localizedName
            let matters = Settings.presentationApps.contains { bundle(id, belongsTo: $0) }
                || s.audioClients.contains { $0.output && bundle($0.bundleID, belongsTo: id) }
            s.frontmostFullscreen = matters && isFullscreen(pid: front.processIdentifier)
        }
        return s
    }

    private static let anyInput = CGEventType(rawValue: ~0)!

    // MARK: Lock state

    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    // MARK: Audio (per app, macOS 14.2+)

    /// CoreAudio process object -> (pid, bundle ID). Objects live as long as their process.
    private static var processInfoCache: [AudioObjectID: (pid: pid_t, bundleID: String)] = [:]

    static func audioClients(checkInput: Bool, outputMatters: (String) -> Bool) -> [AudioClient] {
        let ids: [AudioObjectID] = arrayProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        let live = Set(ids)
        processInfoCache = processInfoCache.filter { live.contains($0.key) }
        var out: [AudioClient] = []
        for id in ids {
            let info: (pid: pid_t, bundleID: String)
            if let cached = processInfoCache[id] {
                info = cached
            } else {
                info = (scalar(id, kAudioProcessPropertyPID) ?? 0, string(id, kAudioProcessPropertyBundleID) ?? "")
                processInfoCache[id] = info
            }
            let input: UInt32 = checkInput ? (scalar(id, kAudioProcessPropertyIsRunningInput) ?? 0) : 0
            let output: UInt32 = outputMatters(info.bundleID) ? (scalar(id, kAudioProcessPropertyIsRunningOutput) ?? 0) : 0
            guard input != 0 || output != 0 else { continue }
            out.append(AudioClient(bundleID: info.bundleID, name: appName(pid: info.pid, bundleID: info.bundleID),
                                   input: input != 0, output: output != 0))
        }
        return out
    }

    /// The user-facing app name: a helper process ("Google Chrome Helper") is shown as its parent app.
    private static var nameCache: [String: String] = [:]
    private static var nameCacheTime = Date.distantPast

    static func appName(pid: pid_t, bundleID: String) -> String {
        if Date().timeIntervalSince(nameCacheTime) > 60 {
            nameCache = [:]
            nameCacheTime = Date()
        }
        let key = "\(pid) \(bundleID)"
        if let cached = nameCache[key] { return cached }
        let name = lookUpName(pid: pid, bundleID: bundleID)
        nameCache[key] = name
        return name
    }

    private static func lookUpName(pid: pid_t, bundleID: String) -> String {
        let apps = NSWorkspace.shared.runningApplications
        if let parent = apps.first(where: { app in
            guard let b = app.bundleIdentifier, app.activationPolicy == .regular else { return false }
            return bundle(bundleID, belongsTo: b)
        }), let name = parent.localizedName {
            return name
        }
        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? (bundleID.isEmpty ? "pid \(pid)" : bundleID)
    }

    static func anyInputDeviceRunning() -> Bool {
        let devices: [AudioDeviceID] = arrayProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        for d in devices {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                  mScope: kAudioDevicePropertyScopeInput,
                                                  mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(d, &addr, 0, nil, &size) == noErr, size > 0 else { continue }
            let running: UInt32 = scalar(d, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0
            if running != 0 { return true }
        }
        return false
    }

    // MARK: Camera

    static func anyCameraRunning() -> Bool {
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, &size) == 0, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, size, &used, &ids)
        for id in ids {
            var rAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            var running: UInt32 = 0
            var rUsed: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &rAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &rUsed, &running) == 0, running != 0 {
                return true
            }
        }
        return false
    }

    // MARK: Full screen

    /// The front app has an on-screen window exactly the size of a display (native full screen or a slideshow).
    static func isFullscreen(pid: pid_t) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let sizes = NSScreen.screens.map { $0.frame.size }
        for w in windows {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String],
                  let rect = CGRect(dictionaryRepresentation: b as! CFDictionary) else { continue }
            if sizes.contains(where: { abs($0.width - rect.width) < 1 && abs($0.height - rect.height) < 1 }) { return true }
        }
        return false
    }

    // MARK: CoreAudio helpers

    private static func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func scalar<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> T? {
        var addr = address(sel)
        var size = UInt32(MemoryLayout<T>.size)
        let ptr = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { ptr.deallocate() }
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, ptr) == noErr else { return nil }
        return ptr.pointee
    }

    private static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = address(sel)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ref) == noErr, let r = ref else { return nil }
        return r.takeRetainedValue() as String
    }

    private static func arrayProperty<T: FixedWidthInteger>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> [T] {
        var addr = address(sel)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var items = [T](repeating: 0, count: Int(size) / MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &items) == noErr else { return [] }
        return items
    }
}

