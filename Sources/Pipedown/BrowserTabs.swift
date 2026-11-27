import AppKit

/// A browser Pipedown can reach into. All of them answer Apple Events, in two dialects: Safari's and
/// the one Chrome and the browsers built on it share.
struct Browser {
    enum Family { case safari, chromium }

    let bundleID: String
    let family: Family

    static let all: [Browser] = [
        Browser(bundleID: "com.apple.Safari", family: .safari),
        Browser(bundleID: "com.apple.SafariTechnologyPreview", family: .safari),
    ] + ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium", "com.brave.Browser",
         "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
         "ru.yandex.desktop.yandex-browser"].map { Browser(bundleID: $0, family: .chromium) }

    static func named(_ bundleID: String) -> Browser? { all.first { $0.bundleID == bundleID } }

    /// The ones that are open now, each with its process. A browser started twice (with two profile
    /// folders, say) is there twice.
    static var running: [(browser: Browser, pid: pid_t)] {
        all.flatMap { browser in
            NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).map { (browser, $0.processIdentifier) }
        }
    }

    /// What a tab and its address are called in this browser's dialect.
    var tabKind: String { family == .safari ? "bTab" : "CrTb" }
    var urlName: String { family == .safari ? "pURL" : "URL " }

    /// Runs a script in the page of a tab and returns what it answered.
    func run(_ script: String, in tab: NSAppleEventDescriptor, of pid: pid_t) -> Result<NSAppleEventDescriptor, AE.Failure> {
        let text = NSAppleEventDescriptor(string: script)
        switch family {
        case .safari: return AE.send(to: pid, "sfri", "dojs", direct: text, ["dcnm": tab])
        case .chromium: return AE.send(to: pid, "CrSu", "ExJa", direct: tab, ["JvSc": text])
        }
    }
}

/// A browser tab with sound.
struct BrowserTab: Equatable {
    /// The browser's bundle identifier, and its process.
    let browser: String
    let pid: pid_t
    /// The window's identifier in the browser and the tab's number in that window, from 1.
    let window: Int
    let index: Int
    let title: String
    let host: String
    /// Where the site's picture is, as the page says.
    let icon: String?
    var playing: Bool
    var level: Double

    var key: String { "\(pid) \(window).\(index)" }
}

/// The browser tabs that are playing, and their levels.
///
/// A browser plays all its tabs through one process, so the system cannot tell them apart. The
/// browser is asked with Apple Events which windows and tabs it has, and in each page the script
/// from `TabScript` reads or sets the level. A level belongs to the page, so it is gone when the
/// page reloads; the last level of each site is remembered here and given to fresh pages of that
/// site. While a browser is playing and some site has a remembered level, the tabs are looked over
/// every two seconds for such fresh pages. When the browsers are silent nothing runs.
final class BrowserTabs {
    enum Access {
        /// The user has not allowed Pipedown to control the browser.
        case notPermitted
        /// The browser's "Allow JavaScript from Apple Events" is off.
        case scriptingOff
    }

    /// The tabs or the access changed.
    var onChange: (() -> Void)?
    private(set) var tabs: [BrowserTab] = []
    /// The browsers Pipedown could not get into, and why.
    var access: [String: Access] {
        Dictionary(troubles.values.map { ($0.browser, $0.access) }, uniquingKeysWith: { first, _ in first })
    }
    private var troubles: [pid_t: (browser: String, access: Access)] = [:]

    /// The browsers that are making sound. Set from outside; turns the two-second look on and off.
    var audible: Set<String> = [] {
        didSet {
            guard audible != oldValue else { return }
            refresh()
            updateWatch()
        }
    }

    private var siteLevels = Preferences.siteLevels
    /// Each browser is looked over on its own, so one that is waiting for the user's permission does
    /// not hold up the others.
    private let scanQueue = DispatchQueue(label: "app.pipedown.tabs.scan", qos: .userInitiated, attributes: .concurrent)
    private let setQueue = DispatchQueue(label: "app.pipedown.tabs.set", qos: .userInteractive)
    private var scanning: Set<pid_t> = []
    private var scanAgain: [pid_t: Bool] = [:]
    /// The browser processes the user has allowed Pipedown to control.
    private var permitted: Set<pid_t> = []
    private var watch: DispatchSourceTimer?
    private var pending: [String: (tab: BrowserTab, level: Double)] = [:]
    private var sending: Set<String> = []

    var hasLevels: Bool { !siteLevels.isEmpty }

    func tabs(of browser: String) -> [BrowserTab] { tabs.filter { $0.browser == browser } }

    // MARK: - Reading

    /// Looks the tabs over, off the main thread. `all` reads every tab; otherwise only pages of sites
    /// with a remembered level are touched, to give fresh ones their level.
    func refresh(all: Bool = true) {
        let running = Browser.running
        // A browser that was closed takes its tabs with it.
        let open = Set(running.map(\.pid))
        if tabs.contains(where: { !open.contains($0.pid) }) || troubles.keys.contains(where: { !open.contains($0) }) {
            tabs.removeAll { !open.contains($0.pid) }
            troubles = troubles.filter { open.contains($0.key) }
            onChange?()
        }
        // The two-second look is for fresh pages of browsers that are playing. A silent browser is
        // left alone: when it starts to play, everything is looked over anyway.
        for (browser, pid) in running where all || audible.contains(browser.bundleID) { look(browser, pid, all: all) }
    }

    private func look(_ browser: Browser, _ pid: pid_t, all: Bool) {
        guard !scanning.contains(pid) else {
            scanAgain[pid] = (scanAgain[pid] ?? false) || all
            return
        }
        scanning.insert(pid)
        let levels = siteLevels
        let known = permitted.contains(pid)
        scanQueue.async { [weak self] in
            let result = Self.scan(browser, pid, permitted: known, levels: levels, all: all)
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning.remove(pid)
                if result.access == .notPermitted { self.permitted.remove(pid) } else { self.permitted.insert(pid) }
                self.finish(browser.bundleID, pid, result.tabs, result.access, all: all)
                if let again = self.scanAgain.removeValue(forKey: pid) { self.look(browser, pid, all: again) }
            }
        }
    }

    private func finish(_ browser: String, _ pid: pid_t, _ found: [BrowserTab], _ trouble: Access?, all: Bool) {
        var changed = troubles[pid]?.access != trouble
        if changed { Log.note("tabs: \(browser) \(trouble.map { "\($0)" } ?? "can be read")") }
        troubles[pid] = trouble.map { (browser, $0) }
        if all || trouble != nil {
            // A level being dragged right now is newer than what the page just reported.
            var found = found
            for i in found.indices {
                if let waiting = pending[found[i].key] { found[i].level = waiting.level }
            }
            if found != tabs.filter({ $0.pid == pid }) {
                tabs = tabs.filter { $0.pid != pid } + found
                changed = true
            }
        }
        if changed { onChange?() }
    }

    private static func scan(_ browser: Browser, _ pid: pid_t, permitted: Bool, levels: [String: Double], all: Bool) -> (access: Access?, tabs: [BrowserTab]) {
        // The system's question comes up here the first time, and this thread waits for the answer.
        // Asking costs 40 ms, so once it has said yes for this process it is not asked again; a later
        // refusal shows as an error of the events.
        guard permitted || AE.permitted(pid) else { return (.notPermitted, []) }
        let started = Date()
        defer { Log.debug("tabs: \(browser.bundleID) looked over in \(Int(Date().timeIntervalSince(started) * 1000)) ms") }
        let asked = AE.get(AE.property("ID  ", of: AE.every("cwin")), from: pid)
        guard case .success(let ids) = asked else {
            Log.debug("tabs: \(browser.bundleID) did not tell its windows: \(asked)")
            return (nil, [])
        }
        var tabs: [BrowserTab] = []
        for window in ids.items.map({ Int($0.int32Value) }) {
            let everyTab = AE.every(browser.tabKind, in: AE.element("cwin", id: window))
            let listed = AE.get(AE.property(browser.urlName, of: everyTab), from: pid)
            guard case .success(let urls) = listed else {
                Log.debug("tabs: \(browser.bundleID) window \(window) did not tell its tabs: \(listed)")
                continue
            }
            var titles: [NSAppleEventDescriptor]?
            for (offset, url) in urls.items.enumerated() {
                guard let url = url.stringValue.flatMap(URL.init(string:)), let host = url.host, url.scheme == "https" || url.scheme == "http" else { continue }
                let saved = levels[host]
                guard all || saved != nil else { continue }
                let tab = AE.element(browser.tabKind, offset + 1, in: AE.element("cwin", id: window))
                let ran = browser.run(TabScript.source(level: saved, force: false), in: tab, of: pid)
                if Log.echo { Log.debug("tabs: \(browser.bundleID) \(window).\(offset + 1) \(host): \(ran)") }
                switch ran {
                case .success(let answer):
                    // Worth a row: a page that is playing.
                    guard all, let state = Self.state(answer.stringValue), state.playing else { continue }
                    if titles == nil {
                        if case .success(let names) = AE.get(AE.property("pnam", of: everyTab), from: pid) { titles = names.items } else { titles = [] }
                    }
                    let title = Self.tidy(titles.flatMap { offset < $0.count ? $0[offset].stringValue : nil } ?? "")
                    tabs.append(BrowserTab(browser: browser.bundleID, pid: pid, window: window, index: offset + 1, title: title, host: host,
                                           icon: state.icon, playing: state.playing, level: state.level))
                case .failure(.notPermitted):
                    return (.notPermitted, [])
                case .failure(.app(_, let message)) where message.contains("JavaScript"):
                    return (.scriptingOff, [])
                case .failure:
                    continue
                }
            }
        }
        return (nil, tabs)
    }

    /// The page's answer: whether it plays, its level, and where its picture is.
    static func state(_ answer: String?) -> (playing: Bool, level: Double, icon: String?)? {
        guard let parts = answer?.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false), parts.count >= 3,
              let level = Double(parts[1]) else { return nil }
        return (parts[0] == "1", level.clamped(0, 1), parts.count > 3 && !parts[3].isEmpty ? String(parts[3]) : nil)
    }

    /// A tab's name without the count of unread things many sites put in front: "(27) Nix - Twitch".
    static func tidy(_ title: String) -> String {
        title.replacingOccurrences(of: #"^\s*\(\d+\+?\)\s*"#, with: "", options: .regularExpression)
    }

    // MARK: - Setting

    /// Sets a tab's level and remembers it for the site. Sent off the main thread; while one message
    /// is on its way, only the newest level waits behind it.
    func setLevel(_ level: Double, of tab: BrowserTab) {
        let level = level > 0.995 ? 1 : level.clamped(0, 1)
        siteLevels[tab.host] = level < 1 ? level : nil
        Preferences.siteLevels = siteLevels
        if let i = tabs.firstIndex(where: { $0.key == tab.key }) { tabs[i].level = level }
        pending[tab.key] = (tab, level)
        pump(tab.key)
        updateWatch()
    }

    /// Every tab and every site back to 100%.
    func resetLevels() {
        siteLevels = [:]
        Preferences.siteLevels = siteLevels
        for tab in tabs where tab.level < 1 {
            pending[tab.key] = (tab, 1)
            pump(tab.key)
        }
        for i in tabs.indices { tabs[i].level = 1 }
        updateWatch()
    }

    private func pump(_ key: String) {
        guard !sending.contains(key), let next = pending.removeValue(forKey: key), let browser = Browser.named(next.tab.browser) else { return }
        let pid = next.tab.pid
        sending.insert(key)
        setQueue.async { [weak self] in
            let target = AE.element(browser.tabKind, next.tab.index, in: AE.element("cwin", id: next.tab.window))
            _ = browser.run(TabScript.source(level: next.level, force: true, host: next.tab.host), in: target, of: pid)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sending.remove(key)
                self.pump(key)
            }
        }
    }

    // MARK: - Fresh pages

    private func updateWatch() {
        let needed = !audible.isEmpty && !siteLevels.isEmpty
        if needed, watch == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.refresh(all: false) }
            timer.resume()
            watch = timer
        } else if !needed, let timer = watch {
            timer.cancel()
            watch = nil
        }
    }
}
