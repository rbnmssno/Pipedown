import AppKit
import CoreAudio

/// Small typed reads of Core Audio properties.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func list<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of zero: T) -> [T] {
        var a = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [T](repeating: zero, count: Int(size) / MemoryLayout<T>.size)
        let status = list.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? list : []
    }

    static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        list(object, selector, of: AudioObjectID(0))
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var a = address(selector)
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &v) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? v : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &v) == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }

    /// The device sound goes out through.
    static var outputDevice: AudioObjectID? {
        value(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    static func uid(of device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    /// Calls `block` on the main queue whenever the property changes. Keep the returned block to stop.
    /// Without a selector, on any change of the object.
    @discardableResult
    static func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector? = nil, _ block: @escaping () -> Void) -> AudioObjectPropertyListenerBlock {
        var a = selector.map { address($0) } ?? anything
        let listener: AudioObjectPropertyListenerBlock = { _, _ in block() }
        AudioObjectAddPropertyListenerBlock(object, &a, .main, listener)
        return listener
    }

    static func stopListening(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector? = nil, _ listener: @escaping AudioObjectPropertyListenerBlock) {
        var a = selector.map { address($0) } ?? anything
        AudioObjectRemovePropertyListenerBlock(object, &a, .main, listener)
    }

    private static let anything = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard, mScope: kAudioObjectPropertyScopeWildcard,
                                                             mElement: kAudioObjectPropertyElementWildcard)
}

/// Which app a process plays for. A browser's sound comes from a helper process, not from the browser.
enum ProcessOwner {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    /// The system's own answer to "which app does this helper work for" (what Activity Monitor shows).
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    /// The app a process plays for: the app it is responsible to, or itself when it answers for itself.
    /// The helper comes second because many helpers are small apps of their own with a name nobody
    /// knows. Nil for the system's own sounds, which belong to no app.
    static func app(of pid: pid_t) -> NSRunningApplication? {
        var candidate = NSRunningApplication(processIdentifier: pid)
        if let r = responsible?(pid), r > 0, r != pid {
            candidate = NSRunningApplication(processIdentifier: r)
        } else if candidate == nil {
            // A command-line program: the nearest parent that is an app.
            var current = pid
            for _ in 0..<6 where candidate == nil {
                current = parentPID(of: current)
                guard current > 1 else { break }
                candidate = NSRunningApplication(processIdentifier: current)
            }
        }
        guard let app = candidate, app.bundleIdentifier != nil, app.bundleURL?.path.hasPrefix("/System/Library/") != true else { return nil }
        return app
    }

    private static func parentPID(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }
}
