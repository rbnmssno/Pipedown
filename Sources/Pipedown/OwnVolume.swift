import AppKit

/// Apps that have a volume of their own which can be set from outside.
///
/// Their sound is never taken from the system: Pipedown moves the app's own volume, the same one its
/// own slider shows. Nothing is captured, so macOS shows no recording mark for them, and the app's
/// slider and Pipedown's stay one and the same thing.
///
/// Two kinds are known:
/// - Spotify and Music keep their volume in a scriptable property (`sound volume`, 0…100). Reading
///   and setting it needs the user's permission to control the app; if it is refused, the app is
///   treated like any other and its sound is taken.
/// - Wisp takes commands and tells its state over distributed notifications:
///   `app.wisp.Wisp.Command` with `Command` "volume" and `Value` 0…100, and
///   `app.wisp.Wisp.PlaybackStateChanged` with `Volume` 0…100.
final class OwnVolume {
    static let wisp = "app.wisp.Wisp"
    private static let scripted: Set<String> = ["com.spotify.client", "com.apple.Music"]
    private static let command = Notification.Name("app.wisp.Wisp.Command")
    private static let state = Notification.Name("app.wisp.Wisp.PlaybackStateChanged")

    /// An app reported another volume than Pipedown knew, or refused to be controlled.
    var onChange: (() -> Void)?
    /// What each app last reported, or was last told.
    private var levels: [String: Double] = [:]
    /// Scriptable apps the user did not let Pipedown control.
    private var refused: Set<String> = []

    // Wisp: at most thirty commands a second, and always the last value.
    private var waiting: Double?
    private var lastSent = Date.distantPast
    private let later = OneShot()

    // Scriptable apps: events go out one at a time off the main thread; while one is on its way,
    // only the newest level waits behind it.
    private let queue = DispatchQueue(label: "app.pipedown.own", qos: .userInteractive)
    private let lock = NSLock()
    private var wanted: [String: Double] = [:]
    /// Processes the user has allowed Pipedown to control. Used on `queue` only.
    private var permitted: Set<pid_t> = []

    func handles(_ bundleID: String) -> Bool {
        bundleID == Self.wisp || (Self.scripted.contains(bundleID) && !refused.contains(bundleID))
    }

    func start() {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reported(_:)), name: Self.state, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        refresh(Self.wisp)
    }

    /// Asks the app what its volume is now. The first time, for a scriptable app, this is where
    /// macOS asks the user whether Pipedown may control it.
    func refresh(_ bundleID: String) {
        if bundleID == Self.wisp { tellWisp("refresh", nil) } else if handles(bundleID) { script(bundleID) }
    }

    /// From 0 to 1; 1 until the app has told otherwise.
    func level(of bundleID: String) -> Double { levels[bundleID] ?? 1 }

    var hasLevels: Bool { levels.contains { $0.value < 0.995 && handles($0.key) } }

    func setLevel(_ level: Double, of bundleID: String) {
        guard handles(bundleID) else { return }
        let level = level.clamped(0, 1)
        levels[bundleID] = level
        guard bundleID == Self.wisp else {
            lock.lock()
            wanted[bundleID] = level
            lock.unlock()
            return script(bundleID)
        }
        waiting = level
        let since = Date().timeIntervalSince(lastSent)
        if since >= 0.033 {
            flush()
        } else if !later.isPending {
            later.schedule(after: 0.033 - since) { [weak self] in self?.flush() }
        }
    }

    func reset() {
        for (id, level) in levels where level < 0.995 { setLevel(1, of: id) }
    }

    // MARK: - Scriptable apps

    /// Sets the level that is waiting for the app, or, with none waiting, reads the app's volume.
    private func script(_ bundleID: String) {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier else { return }
        queue.async { [weak self] in
            guard let self else { return }
            if !self.permitted.contains(pid) {
                guard AE.permitted(pid) else {
                    return DispatchQueue.main.async {
                        self.refused.insert(bundleID)
                        self.onChange?()
                    }
                }
                self.permitted.insert(pid)
            }
            let volume = AE.property("pVol", of: NSAppleEventDescriptor.null())
            self.lock.lock()
            let next = self.wanted.removeValue(forKey: bundleID)
            self.lock.unlock()
            if let next {
                _ = AE.send(to: pid, "core", "setd", direct: volume, ["data": NSAppleEventDescriptor(int32: Int32((next * 100).rounded()))])
            } else if case .success(let answer) = AE.get(volume, from: pid) {
                let level = (Double(answer.int32Value) / 100).clamped(0, 1)
                DispatchQueue.main.async {
                    // Spotify answers one less than it was told; that is not a change.
                    guard abs(level - (self.levels[bundleID] ?? -1)) > 0.015 else { return }
                    self.levels[bundleID] = level
                    self.onChange?()
                }
            }
        }
    }

    // MARK: - Wisp

    private func flush() {
        guard let level = waiting else { return }
        waiting = nil
        lastSent = Date()
        tellWisp("volume", (level * 100).rounded())
    }

    private func tellWisp(_ command: String, _ value: Double?) {
        var info: [String: Any] = ["Command": command]
        if let value { info["Value"] = value }
        DistributedNotificationCenter.default().postNotificationName(Self.command, object: nil, userInfo: info, deliverImmediately: true)
    }

    @objc private func reported(_ note: Notification) {
        // While Pipedown's own changes are on their way, the app's echo of an older one is not news.
        guard waiting == nil, Date().timeIntervalSince(lastSent) > 0.3,
              let volume = (note.userInfo?["Volume"] as? NSNumber)?.doubleValue else { return }
        let level = (volume / 100).clamped(0, 1)
        guard abs(level - (levels[Self.wisp] ?? -1)) > 0.004 else { return }
        levels[Self.wisp] = level
        onChange?()
    }
}
