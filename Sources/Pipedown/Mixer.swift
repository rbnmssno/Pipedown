import AppKit
import CoreAudio

/// An app in the mixer.
struct MixerApp {
    let bundleID: String
    let name: String
    let icon: NSImage?
    let playing: Bool
    let level: Double
}

/// Knows which apps make sound and holds each one's level.
///
/// Core Audio keeps an object for every process that can play. The mixer listens to that list and to
/// each object, so it learns of every start and stop from the system and never has to look by
/// itself. An app set below 100% gets a tap for as long as it runs.
///
/// An app with a volume of its own that can be set from outside (see `OwnVolume`) is never tapped:
/// its level is that volume.
///
/// The system sends no notification for "is playing" itself (`IsRunningOutput`). It does send one
/// when a process starts or stops any sound work and when the devices it uses change, so every
/// notification of the object is taken as a reason to read the flag again.
final class Mixer {
    /// The list of apps changed, or an app started or stopped playing.
    var onChange: (() -> Void)?

    private struct Source {
        let pid: pid_t
        var bundleID: String?
        var playing: Bool
        let listener: AudioObjectPropertyListenerBlock
    }

    private var sources: [AudioObjectID: Source] = [:]
    private let own = OwnVolume()
    private var levels = Preferences.appLevels
    private var taps: [String: AppTap] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// False for a mixer that only looks (a development listing): it must not take any app's sound.
    private let acts: Bool

    init(acts: Bool = true) {
        self.acts = acts
    }

    func start() {
        own.onChange = { [weak self] in self?.onChange?() }
        if acts { own.start() }
        CA.listen(CA.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.reload() }
        CA.listen(CA.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.outputChanged() }
        reload()
    }

    // MARK: - For the panel

    /// Every running app that can make sound, by name, with whether it is playing now.
    func apps() -> [MixerApp] {
        var playing: [String: Bool] = [:]
        for source in sources.values {
            guard let id = source.bundleID else { continue }
            playing[id] = (playing[id] ?? false) || source.playing
        }
        var apps: [MixerApp] = []
        for (id, isPlaying) in playing {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            apps.append(MixerApp(bundleID: id, name: app.localizedName ?? id, icon: app.icon, playing: isPlaying, level: level(of: id)))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isPlaying(_ bundleID: String) -> Bool {
        sources.values.contains { $0.bundleID == bundleID && $0.playing }
    }

    var hasLevels: Bool { !levels.isEmpty || own.hasLevels }

    /// Some app is turned down, but the permission to take apps' sound was refused.
    var captureDenied: Bool { !levels.isEmpty && Capture.state == .denied }

    func level(of bundleID: String) -> Double {
        own.handles(bundleID) ? own.level(of: bundleID) : levels[bundleID] ?? 1
    }

    func setLevel(_ level: Double, of bundleID: String) {
        let level = level.clamped(0, 1)
        guard !own.handles(bundleID) else { return own.setLevel(level, of: bundleID) }
        levels[bundleID] = level > 0.995 ? nil : level
        Preferences.appLevels = levels
        sync(bundleID)
    }

    func resetLevels() {
        own.reset()
        let ids = Array(levels.keys)
        levels = [:]
        Preferences.appLevels = levels
        ids.forEach(sync)
    }

    // MARK: - Processes

    private func reload() {
        let now = Set(CA.ids(CA.system, kAudioHardwarePropertyProcessObjectList))
        var touched: Set<String> = []
        for (object, source) in sources where !now.contains(object) {
            CA.stopListening(object, nil, source.listener)
            sources[object] = nil
            if let id = source.bundleID { touched.insert(id) }
        }
        for object in now where sources[object] == nil {
            guard let pid = CA.value(object, kAudioProcessPropertyPID, pid_t(0)), pid > 0, pid != ownPID else { continue }
            let listener = CA.listen(object) { [weak self] in self?.playingChanged(object) }
            let source = Source(pid: pid, bundleID: owner(of: pid), playing: Self.isRunning(object), listener: listener)
            sources[object] = source
            if let id = source.bundleID { touched.insert(id) }
        }
        // A helper can register with Core Audio a moment before its app is known to the system.
        for (object, source) in sources where source.bundleID == nil {
            guard let id = owner(of: source.pid) else { continue }
            sources[object]?.bundleID = id
            touched.insert(id)
        }
        touched.forEach(sync)
        if !touched.isEmpty { onChange?() }
    }

    private func playingChanged(_ object: AudioObjectID) {
        guard var source = sources[object] else { return }
        let playing = Self.isRunning(object)
        let known = source.bundleID
        if source.bundleID == nil { source.bundleID = owner(of: source.pid) }
        guard playing != source.playing || source.bundleID != known else { return }
        source.playing = playing
        sources[object] = source
        guard let id = source.bundleID else { return }
        Log.debug("\(id): \(playing ? "playing" : "silent")")
        sync(id)
        onChange?()
    }

    private static func isRunning(_ object: AudioObjectID) -> Bool {
        (CA.value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
    }

    private func owner(of pid: pid_t) -> String? {
        guard let app = ProcessOwner.app(of: pid), app.processIdentifier != ownPID else { return nil }
        return app.bundleIdentifier
    }

    // MARK: - Taps

    /// The menu is about to show. Every level is tried again, as the permission may have been given
    /// since, and the playing apps that have a volume of their own are asked what it is now.
    func look() {
        syncAll()
        for id in Set(sources.values.filter(\.playing).compactMap(\.bundleID)) where own.handles(id) { own.refresh(id) }
    }

    private func syncAll() {
        Set(levels.keys).union(taps.keys).forEach(sync)
    }

    /// Brings one app's tap in line with its level and its processes.
    private func sync(_ bundleID: String) {
        guard acts else { return }
        // An app with a volume of its own is never tapped.
        let level = own.handles(bundleID) ? 1 : levels[bundleID] ?? 1
        let objects = sources.filter { $0.value.bundleID == bundleID }.keys.sorted()
        guard level < 1, !objects.isEmpty else {
            if let tap = taps.removeValue(forKey: bundleID) {
                Log.note("\(bundleID): let go")
                AppTap.queue.async { tap.close() }
            }
            return
        }
        if taps[bundleID] == nil {
            // Never before the permission: without it the system hands over silence and still keeps
            // the app away from the speakers.
            switch Capture.state {
            case .granted:
                break
            case .denied:
                return
            case .undecided:
                Capture.request { [weak self] granted in
                    if granted { self?.syncAll() }
                    self?.onChange?()
                }
                return
            }
            Log.note("\(bundleID): taken at \(Int((level * 100).rounded()))%")
        }
        let tap = taps[bundleID] ?? AppTap(gain: Float(level))
        taps[bundleID] = tap
        tap.gain = Float(level)
        let playing = objects.contains { sources[$0]?.playing == true }
        AppTap.queue.async { [weak self] in
            guard !tap.update(processes: objects, playing: playing) else { return }
            DispatchQueue.main.async {
                guard let self, self.taps[bundleID] === tap else { return }
                Log.error("\(bundleID): the system refused the tap")
                self.taps[bundleID] = nil
            }
        }
    }

    /// Every process Core Audio knows, for development.
    func dump() -> String {
        sources.sorted { $0.key < $1.key }.map { object, source in
            "\(object)  pid \(source.pid)  \(source.playing ? "playing" : "silent ")  \(source.bundleID ?? "-")"
        }.joined(separator: "\n")
    }

    private func outputChanged() {
        Log.debug("output device changed")
        for tap in taps.values { AppTap.queue.async { tap.outputChanged() } }
        onChange?()
    }
}
