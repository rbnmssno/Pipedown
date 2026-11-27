import AppKit

/// Development: the real menu with made-up sources, on a stage of its own, for the pictures in the
/// README. Nobody's own tabs or desktop get into them.
///
///     Pipedown --showcase FILE --open-menu 4 [--light] [--settings]
///
/// The menu is popped up in the middle of the sharpest display instead of under the real icon. When
/// it is open, a backdrop with a drawn menu bar goes up behind it and the stage's place on screen is
/// written to FILE as "x,y,width,height", ready for `screencapture -R`.
final class Showcase {
    static let file = Args.value("--showcase")
    static var isOn: Bool { file != nil }
    private var backdrop: NSWindow?

    static func prepare() {
        NSApp.appearance = NSAppearance(named: Args.has("--light") ? .aqua : .darkAqua)
    }

    /// The sources of the picture: a browser set tab by tab, and two apps.
    func rows(favicons: Favicons) -> [SourceRow] {
        func app(_ id: String) -> NSImage {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
        }
        func site(_ host: String) -> NSImage? {
            favicons.picture(of: host, at: "https://\(host)/favicon.ico") ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        }
        let rows = [
            SourceRow(.app, icon: app("com.apple.Safari"), title: "Safari", level: nil) { _ in },
            SourceRow(.tab, icon: site("www.youtube.com"), title: tr("Концерт для фортепиано – YouTube", "Piano Concerto – YouTube"), level: 0.82) { _ in },
            SourceRow(.tab, icon: site("www.twitch.tv"), title: tr("Прямой эфир – Twitch", "Live Stream – Twitch"), level: 0.28) { _ in },
            SourceRow(.app, icon: app("com.apple.Music"), title: tr("Музыка", "Music"), level: 0.6) { _ in },
            SourceRow(.app, icon: app("com.apple.FaceTime"), title: "FaceTime", level: 1) { _ in },
        ]
        return rows
    }

    /// Where the menu is popped up for the picture: on the sharpest display, away from its edges, so
    /// the picture has all its pixels whatever display the user is working on.
    static var corner: NSPoint {
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor } ?? NSScreen.screens[0]
        return NSPoint(x: (screen.frame.midX - 150).rounded(), y: (screen.frame.midY + 190).rounded())
    }

    /// Puts the backdrop behind the open menu and writes down where the stage is.
    func stage(behind menu: NSWindow, hovered: SourceRow?) {
        guard let file = Self.file else { return }
        hovered?.showKnob()
        let light = Args.has("--light")
        let barHeight: CGFloat = 26, width: CGFloat = 620
        let frame = NSRect(x: (menu.frame.midX - width / 2).rounded(), y: menu.frame.minY - 60, width: width, height: menu.frame.height + 60 + 6 + barHeight)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = true
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: menu.level.rawValue - 1)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let gradient = CAGradientLayer()
        gradient.frame = view.bounds
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.colors = (light
            ? [NSColor(srgbRed: 0.80, green: 0.90, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.74, green: 0.95, blue: 0.90, alpha: 1)]
            : [NSColor(srgbRed: 0.09, green: 0.13, blue: 0.26, alpha: 1), NSColor(srgbRed: 0.05, green: 0.36, blue: 0.42, alpha: 1)]).map(\.cgColor)
        view.layer?.addSublayer(gradient)

        // A drawn menu bar: Pipedown's icon above its menu, lit as it is while the menu is open, and a
        // few of the system's own to its right.
        let ink: NSColor = light ? NSColor(white: 0, alpha: 0.85) : .white
        let strip = NSView(frame: NSRect(x: 0, y: frame.height - barHeight, width: frame.width, height: barHeight))
        strip.wantsLayer = true
        strip.layer?.backgroundColor = (light ? NSColor(white: 1, alpha: 0.35) : NSColor(white: 0, alpha: 0.22)).cgColor
        view.addSubview(strip)
        func glyph(_ name: String, at x: CGFloat, size: CGFloat = 14) {
            let image = NSImageView(frame: NSRect(x: x, y: 0, width: 28, height: barHeight))
            image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
            image.contentTintColor = ink
            strip.addSubview(image)
        }
        let ours = menu.frame.minX - frame.minX + 12
        let lit = NSView(frame: NSRect(x: ours - 3, y: (barHeight - 21) / 2, width: 34, height: 21))
        lit.wantsLayer = true
        lit.layer?.cornerRadius = 10.5
        lit.layer?.backgroundColor = ink.withAlphaComponent(0.18).cgColor
        strip.addSubview(lit)
        glyph("slider.horizontal.3", at: ours)
        var x = ours + 44
        for name in ["wifi", "battery.75percent", "switch.2"] {
            glyph(name, at: x, size: name == "battery.75percent" ? 17 : 14)
            x += 38
        }
        let clock = NSTextField(labelWithString: "9:41")
        clock.font = .systemFont(ofSize: 13, weight: .medium)
        clock.textColor = ink
        clock.sizeToFit()
        clock.frame.origin = NSPoint(x: x + 6, y: (barHeight - clock.frame.height) / 2)
        strip.addSubview(clock)

        window.contentView = view
        window.order(.below, relativeTo: menu.windowNumber)
        backdrop = window

        let primary = NSScreen.screens.first?.frame.height ?? 0
        let place = "\(Int(frame.minX)),\(Int(primary - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
        try? place.write(toFile: file, atomically: true, encoding: .utf8)
    }
}
