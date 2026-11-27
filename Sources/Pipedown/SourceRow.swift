import AppKit

/// A slider that looks and behaves like the one in Control Center: a thin line filled up to the
/// value, and a knob that shows only while the pointer is over the row or the slider is being dragged.
final class HoverSlider: NSView {
    /// From 0 to 1.
    private(set) var value: Double
    /// The user moved the slider; `ended` is true on the last report of a drag.
    var onChange: ((Double, _ ended: Bool) -> Void)?
    /// The pointer is over the row.
    var hovered = false {
        didSet { if hovered != oldValue { showKnob() } }
    }

    private let track = CALayer()
    private let fill = CALayer()
    private let knob = CALayer()
    private var dragging = false
    private static let thickness: CGFloat = 4
    private static let knobSize = CGSize(width: 20, height: 13)

    init(value: Double) {
        self.value = value.clamped(0, 1)
        super.init(frame: .zero)
        wantsLayer = true
        track.cornerRadius = Self.thickness / 2
        fill.cornerRadius = Self.thickness / 2
        knob.cornerRadius = Self.knobSize.height / 2
        knob.cornerCurve = .continuous
        knob.shadowOpacity = 0.3
        knob.shadowRadius = 2
        knob.shadowOffset = CGSize(width: 0, height: -0.5)
        knob.opacity = 0
        [track, fill, knob].forEach { layer?.addSublayer($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Sets the value from outside, gliding to it.
    func set(_ value: Double) {
        self.value = value.clamped(0, 1)
        place(animated: true)
    }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        recolor()
    }

    private func recolor() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.backgroundColor = (dark ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 0, alpha: 0.14)).cgColor
        fill.backgroundColor = (dark ? NSColor(white: 1, alpha: 0.95) : NSColor(white: 0, alpha: 0.72)).cgColor
        knob.backgroundColor = NSColor.white.cgColor
        knob.borderWidth = dark ? 0 : 0.5
        knob.borderColor = NSColor(white: 0, alpha: 0.12).cgColor
        CATransaction.commit()
    }

    /// The line runs between the knob's two end positions, so the knob never hangs over an edge.
    private var travel: (start: CGFloat, length: CGFloat) {
        (Self.knobSize.width / 2, max(1, bounds.width - Self.knobSize.width))
    }

    private func place(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        let y = (bounds.height - Self.thickness) / 2
        let x = travel.start + travel.length * CGFloat(value)
        track.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.thickness)
        // Filled by the value itself, so that 100% is a full line; the end lies under the knob.
        fill.frame = CGRect(x: 0, y: y, width: bounds.width * CGFloat(value), height: Self.thickness)
        knob.bounds = CGRect(origin: .zero, size: Self.knobSize)
        knob.position = CGPoint(x: x, y: bounds.midY)
        CATransaction.commit()
    }

    private func showKnob() {
        let shown = hovered || dragging
        CATransaction.begin()
        CATransaction.setAnimationDuration(shown ? 0.18 : 0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        knob.opacity = shown ? 1 : 0
        knob.transform = shown ? CATransform3DIdentity : CATransform3DMakeScale(0.6, 0.6, 1)
        CATransaction.commit()
    }

    // MARK: - Dragging

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        showKnob()
        // The click glides to its point; after that the knob follows the pointer.
        move(to: event, animated: true, ended: false)
        // Inside a menu a control follows the mouse by itself, as the system's sliders do.
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let up = next.type == .leftMouseUp
            if up { dragging = false }
            move(to: next, animated: false, ended: up)
            if up { break }
        }
        dragging = false
        showKnob()
    }

    private func move(to event: NSEvent, animated: Bool, ended: Bool) {
        let x = convert(event.locationInWindow, from: nil).x
        var next = Double((x - travel.start) / travel.length).clamped(0, 1)
        // The ends catch: a little short of an end is the end.
        if next > 0.985 { next = 1 } else if next < 0.015 { next = 0 }
        let changed = next != value
        value = next
        if changed || animated { place(animated: animated) }
        if changed || ended { onChange?(value, ended) }
    }
}

/// A menu row for one source, laid out like the Sound tile of Control Center: the name, and under
/// it a picture with the slider. A tab is the same thing set smaller and further in, under its browser.
/// A browser that is set tab by tab has no slider of its own: its row is just its picture and name.
final class SourceRow: NSView {
    enum Kind { case app, tab }

    static let width: CGFloat = 300
    /// A slider is being dragged. The menu is not rebuilt meanwhile.
    private(set) static var dragging = false
    /// Runs when the drag ends.
    static var onRelease: (() -> Void)?

    let title: String
    private let slider: HoverSlider?
    private var picture: NSButton?
    private let onChange: (Double) -> Void
    /// The level to come back to from mute.
    private var beforeMute: Double?

    /// `level` nil makes a row without a slider.
    init(_ kind: Kind, icon: NSImage?, title: String, level: Double?, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        self.title = title
        let isApp = kind == .app
        slider = level.map { HoverSlider(value: $0) }
        guard let slider else {
            super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 26))
            autoresizingMask = [.width]
            // The name stands where the tabs under it begin.
            let image = NSImageView(frame: NSRect(x: 14, y: 4, width: 16, height: 16))
            image.image = icon
            image.imageScaling = .scaleProportionallyUpOrDown
            addSubview(image)
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 13, weight: .semibold)
            name.lineBreakMode = .byTruncatingTail
            name.frame = NSRect(x: 38, y: 4, width: Self.width - 38 - 14, height: 17)
            name.autoresizingMask = [.width]
            addSubview(name)
            return
        }
        let height: CGFloat = isApp ? 46 : 38
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        autoresizingMask = [.width]

        // A tab starts where its browser's slider does.
        let left: CGFloat = isApp ? 14 : 38, right: CGFloat = 14
        let side: CGFloat = isApp ? 16 : 14
        let sliderLeft = left + side + 8
        let name = NSTextField(labelWithString: title)
        name.font = isApp ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 11.5)
        name.textColor = isApp ? .labelColor : .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        let textHeight: CGFloat = isApp ? 17 : 15
        name.frame = NSRect(x: left, y: height - textHeight - (isApp ? 5 : 2), width: Self.width - left - right, height: textHeight)
        name.autoresizingMask = [.width]
        name.toolTip = title
        addSubview(name)

        if let icon {
            // The picture is the mute button, as the speaker beside the system's own volume slider is.
            let button = NSButton(image: icon, target: self, action: #selector(toggleMute))
            button.isBordered = false
            button.imageScaling = .scaleProportionallyUpOrDown
            button.frame = NSRect(x: left, y: 2 + (20 - side) / 2, width: side, height: side)
            button.toolTip = tr("Выключить или включить звук", "Mute or unmute")
            addSubview(button)
            picture = button
        }

        slider.frame = NSRect(x: sliderLeft, y: 2, width: Self.width - sliderLeft - right, height: 20)
        slider.autoresizingMask = [.width]
        slider.onChange = { [weak self] level, ended in self?.moved(level, ended: ended) }
        addSubview(slider)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        showMute()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { slider?.hovered = true }
    override func mouseExited(with event: NSEvent) { slider?.hovered = false }

    private func showMute() {
        picture?.alphaValue = (slider?.value ?? 1) < 0.005 ? 0.4 : 1
    }

    private func moved(_ level: Double, ended: Bool) {
        showMute()
        onChange(level)
        Self.dragging = !ended
        if ended, let done = Self.onRelease {
            Self.onRelease = nil
            done()
        }
    }

    /// Development: the knob as it shows under the pointer.
    func showKnob() { slider?.hovered = true }

    /// Development: a drag along the slider from one part of its length to another, made of events
    /// handed straight to the slider, so the real pointer stays where it is.
    func drag(from: CGFloat, to: CGFloat) {
        guard let window, let slider else { return }
        func event(_ type: NSEvent.EventType, _ part: CGFloat) -> NSEvent? {
            let point = slider.convert(NSPoint(x: 10 + (slider.bounds.width - 20) * part, y: slider.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        for step in 1...4 {
            if let moved = event(.leftMouseDragged, from + (to - from) * CGFloat(step) / 4) { NSApp.postEvent(moved, atStart: false) }
        }
        if let up = event(.leftMouseUp, to) { NSApp.postEvent(up, atStart: false) }
        if let down = event(.leftMouseDown, from) { slider.mouseDown(with: down) }
    }

    @objc private func toggleMute() {
        guard let slider else { return }
        if slider.value > 0.005 {
            beforeMute = slider.value
            slider.set(0)
        } else {
            slider.set(beforeMute ?? 1)
        }
        showMute()
        onChange(slider.value)
    }
}
