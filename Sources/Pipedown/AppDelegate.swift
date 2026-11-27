import AppKit
import ServiceManagement

/// The menu bar icon and its two menus. A click shows what is playing right now: the apps, each
/// browser with its playing tabs under it, a slider for each, and nothing else. A click with the
/// right button shows the few settings.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let mixer = Mixer()
    private let tabs = BrowserTabs()
    private let favicons = Favicons()
    private let showcase = Showcase.isOn ? Showcase() : nil
    private var item: NSStatusItem?
    private let menu = NSMenu()
    private var menuOpen = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if showcase != nil { Showcase.prepare() }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Pipedown")
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        menu.delegate = self
        self.item = item

        mixer.onChange = { [weak self] in self?.soundChanged() }
        tabs.onChange = { [weak self] in self?.tabsChanged() }
        favicons.onLoad = { [weak self] in self?.rebuildWhenFree() }
        mixer.start()
        soundChanged()

        // Development: a look over every open browser's tabs right away, whoever is playing.
        if Args.has("--scan") { tabs.refresh() }
        // Development: the menu opens by itself for a few seconds, to be looked at.
        if let seconds = Args.value("--open-menu").flatMap(Double.init) { openForDevelopment(seconds) }
    }

    /// Opens a menu, closes it after `seconds`, and in between makes the drags asked for with
    /// `--drag NAME FROM TO [NAME FROM TO ...]`, one a second; `--settings` opens the right-click
    /// menu instead. Timers, not the main queue: the menu is opened from inside one of them, and a
    /// queue does not run its next block inside another.
    private func openForDevelopment(_ seconds: Double) {
        func later(_ delay: Double, _ block: @escaping () -> Void) {
            let timer = Timer(timeInterval: delay, repeats: false) { _ in block() }
            RunLoop.main.add(timer, forMode: .common)
        }
        let shown = Args.has("--settings") ? settingsMenu() : menu
        later(1.5 + seconds) { shown.cancelTracking() }
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--drag") {
            for (n, at) in stride(from: i + 1, to: a.count - 2, by: 3).enumerated() {
                guard let from = Double(a[at + 1]), let to = Double(a[at + 2]) else { break }
                later(2.3 + Double(n)) { [weak self] in
                    let row = self?.menu.items.compactMap { $0.view as? SourceRow }.first { $0.title == a[at] }
                    Log.debug("drag \(a[at]) \(from) → \(to): \(row == nil ? "no such row" : "row found")")
                    row?.drag(from: from, to: to)
                }
            }
        }
        // --showcase FILE: a stage behind the open menu, for pictures; --hover NAME shows that row's knob.
        if let showcase {
            later(2.1) { [weak self] in
                guard let self else { return }
                let rows = self.menu.items.compactMap { $0.view as? SourceRow }
                let window = (shown === self.menu ? rows.first?.window : nil)
                    ?? NSApp.windows.first { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }
                guard let window else { return Log.debug("showcase: no menu window") }
                showcase.stage(behind: window, hovered: rows.first { $0.title == Args.value("--hover") })
            }
            later(1.5) { shown.popUp(positioning: nil, at: Showcase.corner, in: nil) }
        } else {
            later(1.5) { [weak self] in self?.show(shown) }
        }
    }

    /// A tab started or stopped playing. Its site's picture is sent for now, so that it is there by
    /// the time the menu is opened.
    private func tabsChanged() {
        for tab in tabs.tabs { _ = favicons.picture(of: tab.host, at: tab.icon) }
        rebuildWhenFree()
    }

    /// An app appeared, left, started or stopped playing.
    private func soundChanged() {
        tabs.audible = Set(Browser.all.map(\.bundleID).filter(mixer.isPlaying))
        rebuildWhenFree()
    }

    // MARK: - Menus

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        show(secondary ? settingsMenu() : menu)
    }

    /// Shows a menu under the icon. The icon has no menu of its own, or both buttons would open it.
    private func show(_ menu: NSMenu) {
        guard let item else { return }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        mixer.look()
        if !tabs.audible.isEmpty { tabs.refresh() }
    }

    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    /// Shows a change in the open menu, but not under a slider that is being dragged.
    private func rebuildWhenFree() {
        guard menuOpen else { return }
        if SourceRow.dragging {
            SourceRow.onRelease = { [weak self] in self?.rebuildWhenFree() }
        } else {
            rebuild()
        }
    }

    private func rebuild() {
        menu.removeAllItems()
        if let showcase {
            menu.addItem(header())
            showcase.rows(favicons: favicons).forEach(add)
            return
        }
        var any = false
        for app in mixer.apps() {
            let id = app.bundleID
            let playingTabs = tabs.tabs(of: id).filter(\.playing)
            guard app.playing || !playingTabs.isEmpty else { continue }
            if !any { menu.addItem(header()) }
            any = true
            // A browser whose tabs are listed is set tab by tab, inside the pages, where nothing has
            // to be captured. Its own slider would take the whole browser's sound, so it shows only
            // when no tab can be reached, or while the browser is still turned down from before.
            let ownSlider = playingTabs.isEmpty || app.level < 1
            add(SourceRow(.app, icon: app.icon ?? NSWorkspace.shared.icon(for: .application), title: app.name, level: ownSlider ? app.level : nil) { [weak self] in
                self?.mixer.setLevel($0, of: id)
            })
            for tab in playingTabs {
                // The same name and picture the tab has in the browser.
                let picture = favicons.picture(of: tab.host, at: tab.icon) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
                add(SourceRow(.tab, icon: picture, title: tab.title.isEmpty ? tab.host : tab.title, level: tab.level) { [weak self] in
                    self?.tabs.setLevel($0, of: tab)
                })
            }
            // What stands between Pipedown and this browser's tabs, if anything.
            switch tabs.access[id] {
            case .notPermitted:
                menu.addItem(action(tr("Нет доступа к вкладкам…", "No access to the tabs…"), #selector(openAutomationSettings), indent: true))
            case .scriptingOff:
                let hint = action(tr("Вкладки: нужна одна настройка…", "Tabs need one setting…"), #selector(explainScripting(_:)), indent: true)
                hint.tag = Browser.named(id)?.family == .chromium ? 1 : 0
                menu.addItem(hint)
            case nil:
                break
            }
        }
        if !any {
            let none = NSMenuItem(title: tr("Сейчас ничего не играет", "Nothing is playing right now"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        if mixer.captureDenied {
            menu.addItem(.separator())
            menu.addItem(action(tr("Нет доступа к звуку программ…", "No access to app audio…"), #selector(openCaptureSettings)))
        }
    }

    /// The right-click menu: what is needed once in a while.
    private func settingsMenu() -> NSMenu {
        let settings = NSMenu()
        let reset = action(tr("Вернуть всё на 100%", "Reset Everything to 100%"), #selector(resetLevels))
        if !(mixer.hasLevels || tabs.hasLevels) {
            reset.action = nil
            reset.isEnabled = false
        }
        settings.autoenablesItems = false
        settings.addItem(reset)
        let login = action(tr("Запускать при входе", "Open at Login"), #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        settings.addItem(login)
        settings.addItem(.separator())
        settings.addItem(NSMenuItem(title: tr("Выйти из Pipedown", "Quit Pipedown"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return settings
    }

    /// The menu's title. The system's own section header looks the same but stands in a lot of
    /// empty room; this one sits close to the top and to the first row, so that the room above it
    /// is about the room under the last slider (13 and 16 points, measured on screen).
    private func header() -> NSMenuItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: SourceRow.width, height: 19))
        view.autoresizingMask = [.width]
        let label = NSTextField(labelWithString: tr("Громкость", "Volume"))
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.frame = NSRect(x: 14, y: 1, width: SourceRow.width - 28, height: 14)
        view.addSubview(label)
        let item = NSMenuItem()
        item.view = view
        return item
    }

    private func add(_ row: SourceRow) {
        let item = NSMenuItem()
        item.view = row
        menu.addItem(item)
    }

    private func action(_ title: String, _ selector: Selector, indent: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        // Under the name of the browser it is about.
        if indent { item.indentationLevel = 2 }
        return item
    }

    // MARK: - Actions

    @objc private func resetLevels() {
        mixer.resetLevels()
        tabs.resetLevels()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.error("login item: \(error.localizedDescription)")
        }
    }

    @objc private func openCaptureSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
    }

    @objc private func openAutomationSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    @objc private func explainScripting(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = tr("Громкость вкладок", "Volume of tabs")
        let why = tr("Браузер играет все вкладки одним процессом, поэтому громкость вкладки Pipedown меняет внутри страницы. Браузер должен это разрешить:\n\n",
                     "A browser plays all its tabs through one process, so Pipedown changes a tab's volume inside the page. The browser has to allow it:\n\n")
        let how = sender.tag == 0
            ? tr("Safari → Настройки → Дополнения → «Показывать функции для веб-разработчиков», затем Настройки → Разработчик → «Разрешить JavaScript из Apple Events».",
                 "Safari → Settings → Advanced → \"Show features for web developers\", then Settings → Developer → \"Allow JavaScript from Apple Events\".")
            : tr("В меню браузера: Вид → Разработчикам → «Разрешить JavaScript из событий Apple».",
                 "In the browser's menu: View → Developer → \"Allow JavaScript from Apple Events\".")
        alert.informativeText = why + how
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
