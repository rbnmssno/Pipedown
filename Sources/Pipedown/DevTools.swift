import AppKit
import AVFoundation
import CoreAudio

/// Command-line modes for development. None of them is used by the app itself.
///
///     Pipedown --sources                     every process Core Audio knows, and the apps of the menu
///     Pipedown --tabs                        the playing tabs of the open browsers
///     Pipedown --tab-set WINDOW TAB PERCENT  sets one tab's level (in Safari, or --browser BUNDLE-ID)
///     Pipedown --tab-eval WINDOW TAB SCRIPT  runs a script in a tab's page and prints its answer (same --browser)
///     Pipedown --own-set BUNDLE-ID PERCENT   sets the volume of an app that has one of its own, and prints what it reports
///     Pipedown --tab-script PERCENT          prints the script that sets a page's level, to try in a browser's console
///     Pipedown --rows FILE                   draws sample menu rows into a picture, to check the layout
///     Pipedown --open-menu SECONDS           the app as usual, and its menu opens by itself for that long
///                                         (--settings: the right-click menu; --drag NAME FROM TO: a drag of a row's slider;
///                                         --scan: a look over every browser's tabs at once; --showcase FILE: see Showcase)
///     Pipedown --self-test FILE              plays a tone too quiet to hear through a tap and writes what came out
enum DevTools {
    /// True when a mode handled the launch.
    static func run() -> Bool {
        if Args.has("--sources") { sources() } else if Args.has("--tabs") { tabs() } else if Args.has("--tab-set") { tabSet() }
        else if Args.has("--own-set") { ownSet() } else if Args.has("--tab-eval") { tabEval() }
        else if let percent = Args.value("--tab-script").flatMap(Double.init) { print(TabScript.source(level: percent / 100, force: true)) }
        else if let file = Args.value("--rows") { rows(file) }
        else if let file = Args.value("--self-test") { SelfTest(file).run() } else if let file = Args.value("--tone") { tone(file) }
        else { return false }
        return true
    }

    private static func sources() {
        let mixer = Mixer(acts: false)
        mixer.start()
        print(mixer.dump())
        print("--- menu")
        for app in mixer.apps() { print("\(app.playing ? "playing" : "silent ")  \(Int(app.level * 100))%  \(app.name)  [\(app.bundleID)]") }
        print("--- capture permission: \(Capture.state)")
        if let output = CA.outputDevice {
            let rate = CA.value(output, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0
            let transport = CA.value(output, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
            let code = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: transport >> $0) }, encoding: .ascii) ?? "?"
            let ins = CA.list(output, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, of: AudioObjectID(0)).count
            let outs = CA.list(output, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, of: AudioObjectID(0)).count
            print("--- output: \(CA.string(output, kAudioObjectPropertyName) ?? "?"), \(Int(rate)) Hz, transport \(code), streams in \(ins) out \(outs)")
        }
    }

    private static func tabs() {
        let tabs = BrowserTabs()
        var done = false
        tabs.onChange = { done = true }
        let started = Date()
        tabs.refresh()
        while !done, Date().timeIntervalSince(started) < 8 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        print("\(Int(Date().timeIntervalSince(started) * 1000)) ms; no way into: \(tabs.access)")
        for tab in tabs.tabs { print("\(tab.key)  \(tab.playing ? "playing" : "silent ")  \(Int((tab.level * 100).rounded()))%  \(tab.host)  \(tab.title)") }
    }

    /// The browser's process: the one named with --pid, or the only one.
    private static func process(of browser: Browser) -> pid_t? {
        Args.value("--pid").flatMap { pid_t($0) } ?? NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first?.processIdentifier
    }

    private static func tabEval() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--tab-eval"), i + 3 < a.count, let window = Int(a[i + 1]), let index = Int(a[i + 2]),
              let browser = Browser.named(Args.value("--browser") ?? "com.apple.Safari"), let pid = process(of: browser) else { return }
        let target = AE.element(browser.tabKind, index, in: AE.element("cwin", id: window))
        switch browser.run(a[i + 3], in: target, of: pid) {
        case .success(let answer): print(answer.stringValue ?? "(no text)")
        case .failure(let failure): print("failed: \(failure)")
        }
    }

    private static func ownSet() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--own-set"), i + 2 < a.count, let percent = Double(a[i + 2]) else { return }
        let own = OwnVolume()
        guard own.handles(a[i + 1]) else { return print("\(a[i + 1]) has no volume of its own that Pipedown knows how to set") }
        own.start()
        own.refresh(a[i + 1])
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard own.handles(a[i + 1]) else { return print("not allowed to control \(a[i + 1])") }
        print("reported before: \(Int((own.level(of: a[i + 1]) * 100).rounded()))%")
        own.setLevel(percent / 100, of: a[i + 1])
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        own.refresh(a[i + 1])
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        print("reported after:  \(Int((own.level(of: a[i + 1]) * 100).rounded()))%")
    }

    private static func tabSet() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--tab-set"), i + 3 < a.count, let window = Int(a[i + 1]), let index = Int(a[i + 2]), let percent = Double(a[i + 3]),
              let browser = Browser.named(Args.value("--browser") ?? "com.apple.Safari"), let pid = process(of: browser) else { return }
        let target = AE.element(browser.tabKind, index, in: AE.element("cwin", id: window))
        // A percent below zero closes the tab instead: for clearing away a page opened for a test.
        guard percent >= 0 else { return print(AE.send(to: pid, "core", "clos", direct: target)) }
        print(browser.run(TabScript.source(level: percent / 100, force: true), in: target, of: pid))
    }

    private static func rows(_ file: String) {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: Args.has("--light") ? .aqua : .darkAqua)
        func icon(_ id: String) -> NSImage {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
        }
        // Two real site pictures, fetched the way the app fetches them; a globe stands in for a missing one.
        let favicons = Favicons()
        let sites = ["www.twitch.tv", "www.youtube.com"]
        func picture(_ host: String) -> NSImage? { favicons.picture(of: host, at: "https://\(host)/favicon.ico") }
        let started = Date()
        while sites.contains(where: { picture($0) == nil }), Date().timeIntervalSince(started) < 5 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        let rows = [
            SourceRow(.app, icon: icon("com.google.Chrome"), title: "Google Chrome", level: 0.45) { _ in },
            SourceRow(.app, icon: icon("com.apple.Safari"), title: "Safari", level: 1) { _ in },
            SourceRow(.tab, icon: picture(sites[0]) ?? globe, title: BrowserTabs.tidy("(27) Nix - Twitch"), level: 1) { _ in },
            SourceRow(.tab, icon: picture(sites[1]) ?? globe, title: BrowserTabs.tidy("(3) A video with a long name that does not fit in the row - YouTube"), level: 0.2) { _ in },
            SourceRow(.tab, icon: globe, title: "A site without a picture", level: 0.6) { _ in },
            SourceRow(.app, icon: icon("com.spotify.client"), title: "Spotify", level: 0.7) { _ in },
        ]
        let height = rows.reduce(CGFloat(10)) { $0 + $1.frame.height }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SourceRow.width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: SourceRow.width, height: height))
        box.wantsLayer = true
        window.contentView = box
        var y = height - 5
        for row in rows {
            y -= row.frame.height
            row.frame.origin = NSPoint(x: 0, y: y)
            box.addSubview(row)
        }
        box.layoutSubtreeIfNeeded()
        // --hover N: the N-th row as it looks under the pointer.
        if let n = Args.value("--hover").flatMap(Int.init), rows.indices.contains(n) {
            rows[n].mouseEntered(with: NSEvent())
            CATransaction.flush()
        }
        box.layer?.backgroundColor = (Args.has("--light") ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.16, alpha: 1)).cgColor
        guard let bitmap = box.bitmapImageRepForCachingDisplay(in: box.bounds) else { return }
        box.cacheDisplay(in: box.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }

    /// A helper for the self-test: a process that plays a sound file when told to on its input.
    private static func tone(_ file: String) {
        guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: file)) else { return }
        player.prepareToPlay()
        print("ready")
        fflush(stdout)
        while let line = readLine() {
            if line == "play" {
                player.currentTime = 0
                player.play()
            }
        }
    }
}

/// Plays a tone too quiet to hear through a tap at 25% and writes down what came through and when.
/// Needs the app's own permission, so it is started as the app: `open -n Pipedown.app --args
/// --self-test FILE`.
private final class SelfTest {
    private let file: String
    private var lines: [String] = []

    init(_ file: String) { self.file = file }

    private func note(_ line: String) {
        lines.append(line)
        try? (lines.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func run() {
        note("capture permission: \(Capture.state)")
        if Capture.state == .undecided {
            var answer: Bool?
            Capture.request { answer = $0 }
            let asked = Date()
            while answer == nil, Date().timeIntervalSince(asked) < 180 { wait(0.2) }
            note("asked: \(answer.map { $0 ? "granted" : "denied" } ?? "no answer in 3 minutes")")
        }
        guard Capture.state == .granted else { return note("stopped: no permission") }
        guard let output = CA.outputDevice else { return note("stopped: no output device") }
        let rate = CA.value(output, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0
        note("output: \(CA.string(output, kAudioObjectPropertyName) ?? "?"), \(Int(rate)) Hz")

        let wav = NSTemporaryDirectory() + "pipedown-tone.wav"
        guard writeTone(wav) else { return note("stopped: no tone file") }

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func ms(_ from: UInt64, _ to: UInt64) -> String {
            to >= from ? String(format: "%.1f", Double(to - from) * Double(timebase.numer) / Double(timebase.denom) / 1e6) : "-"
        }
        func update(_ tap: AppTap, _ objects: [AudioObjectID], playing: Bool) -> Bool {
            AppTap.queue.sync { tap.update(processes: objects, playing: playing) }
        }

        note("")
        note("1. A process starts playing under a tap at 25%")
        guard let first = Helper(wav) else { return note("   no helper process") }
        let tap = AppTap(gain: 0.25)
        tap.shared.pointee.measure = true
        guard update(tap, [first.object], playing: false) else { return note("   the tap was refused") }
        var ranAt: UInt64 = 0
        let listener = CA.listen(first.object) {
            guard ranAt == 0, first.isPlaying else { return }
            ranAt = mach_absolute_time()
            AppTap.queue.async { tap.update(processes: [first.object], playing: true) }
        }
        wait(1)
        note("   while the process is silent: \(tap.shared.pointee.calls) callbacks in 1 s")
        var playAt = mach_absolute_time()
        first.play()
        wait(2.5)
        CA.stopListening(first.object, nil, listener)
        var s = tap.shared.pointee
        note("   the system told of the start after \(ranAt == 0 ? "-" : ms(playAt, ranAt)) ms")
        note("   first sound through the tap after \(s.firstHeard == 0 ? "-" : ms(playAt, s.firstHeard)) ms")
        note("   samples with sound: \(s.heardFrames) of \(Int(rate)) played")
        note(String(format: "   loudest sample in %.6f, out %.6f (the tone is 0.001000)", s.peakIn, s.peakOut))

        note("")
        note("2. A second process of the same app joins the tap")
        guard let second = Helper(wav) else { return note("   no helper process") }
        guard update(tap, [first.object, second.object].sorted(), playing: true) else { return note("   the tap was refused") }
        tap.shared.pointee.heardFrames = 0
        tap.shared.pointee.firstHeard = 0
        tap.shared.pointee.peakIn = 0
        tap.shared.pointee.peakOut = 0
        wait(0.5)
        playAt = mach_absolute_time()
        second.play()
        wait(2.5)
        s = tap.shared.pointee
        note("   first sound through the tap after \(s.firstHeard == 0 ? "-" : ms(playAt, s.firstHeard)) ms")
        note("   samples with sound: \(s.heardFrames) of \(Int(rate)) played")
        note(String(format: "   loudest sample in %.6f, out %.6f", s.peakIn, s.peakOut))

        AppTap.queue.sync { tap.close() }

        note("")
        note("3. The playback starts half a second after the process")
        guard let third = Helper(wav) else { return note("   no helper process") }
        let late = AppTap(gain: 0.25)
        late.shared.pointee.measure = true
        guard update(late, [third.object], playing: false) else { return note("   the tap was refused") }
        wait(0.5)
        playAt = mach_absolute_time()
        third.play()
        wait(0.5)
        _ = update(late, [third.object], playing: true)
        wait(2.5)
        s = late.shared.pointee
        note("   first sound through the tap after \(s.firstHeard == 0 ? "-" : ms(playAt, s.firstHeard)) ms")
        note("   samples with sound: \(s.heardFrames) of \(Int(rate)) played")
        AppTap.queue.sync { late.close() }
        note("")
        note("done")
    }

    /// A process of our own that plays the tone when told to.
    private final class Helper {
        let object: AudioObjectID
        private let process = Process()
        private let input = Pipe()

        init?(_ wav: String) {
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--tone", wav]
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            guard (try? process.run()) != nil else { return nil }
            _ = output.fileHandleForReading.availableData
            // Core Audio's object for it appears a moment after it has opened its player.
            var found = AudioObjectID(kAudioObjectUnknown)
            let started = Date()
            let pid = process.processIdentifier
            while found == kAudioObjectUnknown, Date().timeIntervalSince(started) < 3 {
                found = CA.ids(CA.system, kAudioHardwarePropertyProcessObjectList).first { CA.value($0, kAudioProcessPropertyPID, pid_t(0)) == pid } ?? found
                if found == kAudioObjectUnknown { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            }
            object = found
            if found == kAudioObjectUnknown {
                process.terminate()
                return nil
            }
        }

        var isPlaying: Bool { (CA.value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0 }

        func play() { input.fileHandleForWriting.write(Data("play\n".utf8)) }

        deinit { process.terminate() }
    }

    /// One second of a 440 Hz tone at a thousandth of full scale: far below anything a speaker shows.
    private func writeTone(_ path: String) -> Bool {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000), let channels = buffer.floatChannelData else { return false }
        buffer.frameLength = 48000
        for i in 0..<48000 {
            let sample = Float(sin(2 * Double.pi * 440 * Double(i) / 48000)) * 0.001
            channels[0][i] = sample
            channels[1][i] = sample
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false]
        try? FileManager.default.removeItem(atPath: path)
        guard let file = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: settings) else { return false }
        return (try? file.write(from: buffer)) != nil
    }
}
