import AppKit

/// An animated picture of one setup step. Drawn in code with system colours, so it follows light and dark mode.
class Scene: NSView {
    /// Holds the animation at one moment. Used for still renders.
    var pinnedTime: Double?
    var loop: Double { 6 }
    /// The moment shown when Reduce Motion is on: the step already done.
    var restingTime: Double { loop - 0.6 }
    private var timer: Timer?
    private var started = ProcessInfo.processInfo.systemUptime

    override var isFlipped: Bool { true }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var time: Double {
        if let pinnedTime { return pinnedTime }
        if reduceMotion { return restingTime }
        return (ProcessInfo.processInfo.systemUptime - started).truncatingRemainder(dividingBy: loop)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, self.pinnedTime == nil, !self.reduceMotion else { return }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        frame.fill()
        NSColor.separatorColor.setStroke()
        frame.stroke()
        NSGraphicsContext.saveGraphicsState()
        frame.addClip()
        drawScene(at: time)
        NSGraphicsContext.restoreGraphicsState()
    }

    func drawScene(at t: Double) {}
}

// MARK: - Scenes

/// Hold the shortcut, speak, and the words appear.
final class WelcomeScene: Scene {
    private let shortcut: Shortcut

    init(shortcut: Shortcut) {
        self.shortcut = shortcut
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var loop: Double { 6.4 }
    override var restingTime: Double { 5.6 }

    override func drawScene(at t: Double) {
        let width: CGFloat = 156, gap: CGFloat = 40, height: CGFloat = 118
        let left = bounds.midX - (width * 3 + gap * 2) / 2
        let top = bounds.midY - (height + 34) / 2
        let tiles = (0..<3).map { NSRect(x: left + CGFloat($0) * (width + gap), y: top, width: width, height: height) }
        let held = shortcut.usesCapsLock ? (t > 0.3 && t < 0.6) || (t > 3.0 && t < 3.3) : t > 0.3 && t < 3.2
        let speaking = t > 0.6 && t < 3.1
        let transcribing = t >= 3.1 && t < 3.6
        let active = [t > 0.3 && t < 3.3, speaking || transcribing, t >= 3.6]

        for (index, tile) in tiles.enumerated() {
            fill(tile, radius: 12, .controlBackgroundColor)
            outline(tile, radius: 12, active[index] ? .controlAccentColor : .separatorColor, width: active[index] ? 2 : 1)
            if index < 2 {
                write("→", in: NSRect(x: tile.maxX, y: tile.minY, width: gap, height: tile.height), size: 18, color: .tertiaryLabelColor)
            }
        }

        keycaps(shortcut.keycaps, center: NSPoint(x: tiles[0].midX, y: tiles[0].midY), height: 42, pressed: held, maxWidth: width - 20)

        let levels = (0..<16).map { speaking ? voice($0, t) : 0.04 }
        indicator(center: NSPoint(x: tiles[1].midX, y: tiles[1].midY), width: 136, levels: levels,
                  message: transcribing ? "Transcribing…" : nil)

        let field = NSRect(x: tiles[2].minX + 12, y: tiles[2].midY - 17, width: width - 24, height: 34)
        let phrase = "See you at 3 pm!"
        let typed = phase(t, 3.6, 4.9)
        let shown = t < 3.6 ? "" : String(phrase.prefix(Int((typed * CGFloat(phrase.count)).rounded(.down))))
        textField(field, text: shown, caret: Int(t * 2.4) % 2 == 0 || (t > 3.6 && typed < 1))

        let captions = [shortcut.usesCapsLock ? "Tap Caps Lock" : "Hold " + shortcut.label, "Speak", "Your words appear"]
        for (index, tile) in tiles.enumerated() {
            numbered(index + 1, captions[index], centerX: tile.midX, y: tile.maxY + 16, active: active[index])
        }
    }
}

/// The macOS microphone prompt, with the pointer clicking Allow.
final class MicrophoneScene: Scene {
    private let granted: Bool

    init(granted: Bool) {
        self.granted = granted
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var loop: Double { 4.6 }
    override var restingTime: Double { 1.5 }

    override func drawScene(at t: Double) {
        if granted {
            done("mic.fill", "Microphone is on")
            return
        }
        let card = NSRect(x: bounds.midX - 150, y: bounds.midY - 84, width: 300, height: 168)
        shadowed { self.fill(card, radius: 12, .windowBackgroundColor) }
        outline(card, radius: 12, .separatorColor)
        draw(NSApp.applicationIconImage, in: NSRect(x: card.midX - 22, y: card.minY + 14, width: 44, height: 44))
        write("“Parra” would like to access the microphone.", in: NSRect(x: card.minX + 24, y: card.minY + 62, width: card.width - 48, height: 32),
              size: 12, weight: .bold, wrap: true)
        write("Parra records audio while you hold your dictation shortcut.", in: NSRect(x: card.minX + 24, y: card.minY + 96, width: card.width - 48, height: 28),
              size: 10.5, color: .secondaryLabelColor, wrap: true)
        let deny = NSRect(x: card.minX + 16, y: card.maxY - 36, width: (card.width - 40) / 2, height: 24)
        let allow = NSRect(x: deny.maxX + 8, y: deny.minY, width: deny.width, height: 24)
        fill(deny, radius: 6, NSColor.labelColor.withAlphaComponent(0.1))
        write("Don’t Allow", in: deny, size: 11.5)
        let clicking = t > 1.8 && t < 2.0
        fill(allow, radius: 6, clicking ? NSColor.controlAccentColor.blended(withFraction: 0.25, of: .black) ?? .controlAccentColor : .controlAccentColor)
        write("Allow", in: allow, size: 11.5, weight: .medium, color: .white)
        if t < 1.8 { pulse(allow, radius: 6, at: t) }

        let target = NSPoint(x: allow.midX + 8, y: allow.midY + 2)
        let start = NSPoint(x: card.maxX + 70, y: card.maxY + 20)
        pointer(at: mix(start, target, eased(phase(t, 0.4, 1.6))))
        ripple(at: target, phase(t, 1.8, 2.4))

        let fade = phase(t, 2.3, 2.6) * (1 - phase(t, 4.2, 4.5))
        if fade > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSColor.windowBackgroundColor.withAlphaComponent(0.9 * fade).setFill()
            NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
            NSGraphicsContext.current?.cgContext.setAlpha(fade)
            checkmark(center: NSPoint(x: card.midX, y: card.midY - 10), size: 40)
            write("Allowed", in: NSRect(x: card.minX, y: card.midY + 18, width: card.width, height: 20), size: 13, weight: .semibold)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// System Settings at Privacy & Security → a privacy list, with Parra being switched on.
final class PrivacyScene: Scene {
    enum List {
        case accessibility, microphone

        var title: String { self == .accessibility ? "Accessibility" : "Microphone" }
        var detail: String {
            self == .accessibility
                ? "Allow the applications below to control your computer."
                : "Allow the applications below to access your microphone."
        }
        var done: String { self == .accessibility ? "✓ Parra can paste" : "✓ Parra can listen" }
    }

    private let list: List
    private let granted: Bool

    init(_ list: List, granted: Bool) {
        self.list = list
        self.granted = granted
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var loop: Double { 5.6 }
    override var restingTime: Double { 3.5 }

    override func drawScene(at t: Double) {
        let frame = NSRect(x: bounds.midX - 270, y: bounds.midY - 88, width: 540, height: 176)
        shadowed { self.fill(frame, radius: 10, .windowBackgroundColor) }

        // Sidebar
        let sidebar = NSRect(x: frame.minX, y: frame.minY, width: 160, height: frame.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).addClip()
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        sidebar.fill()
        NSGraphicsContext.restoreGraphicsState()
        outline(frame, radius: 10, .separatorColor)
        trafficLights(at: NSPoint(x: sidebar.minX + 16, y: sidebar.minY + 14))
        let search = NSRect(x: sidebar.minX + 10, y: sidebar.minY + 28, width: sidebar.width - 20, height: 20)
        fill(search, radius: 6, NSColor.labelColor.withAlphaComponent(0.07))
        write("Search", in: search.insetBy(dx: 8, dy: 0), size: 10.5, color: .tertiaryLabelColor, align: .left)
        let items: [(String, NSColor)] = [
            ("General", .systemGray), ("Accessibility", .systemBlue), ("Privacy & Security", .systemBlue),
            ("Desktop & Dock", .darkGray), ("Displays", .systemBlue)
        ]
        var privacyRow = NSRect.zero
        for (index, item) in items.enumerated() {
            let row = NSRect(x: sidebar.minX + 8, y: sidebar.minY + 56 + CGFloat(index) * 22, width: sidebar.width - 16, height: 20)
            let selected = item.0 == "Privacy & Security"
            if selected {
                fill(row, radius: 5, .controlAccentColor)
                privacyRow = row
            }
            fill(NSRect(x: row.minX + 6, y: row.midY - 7, width: 14, height: 14), radius: 4, selected ? .white : item.1)
            write(item.0, in: NSRect(x: row.minX + 26, y: row.minY, width: row.width - 30, height: row.height),
                  size: 11, color: selected ? .white : .labelColor, align: .left)
        }
        badge(1, at: NSPoint(x: privacyRow.maxX + 2, y: privacyRow.midY))

        // The privacy list
        let pane = NSRect(x: sidebar.maxX + 18, y: frame.minY, width: frame.maxX - sidebar.maxX - 36, height: frame.height)
        write("‹", in: NSRect(x: pane.minX, y: pane.minY + 8, width: 12, height: 22), size: 16, color: .secondaryLabelColor, align: .left)
        write(list.title, in: NSRect(x: pane.minX + 18, y: pane.minY + 8, width: 120, height: 22), size: 13, weight: .bold, align: .left)
        badge(2, at: NSPoint(x: pane.minX + 18 + textWidth(list.title, size: 13, weight: .bold) + 14, y: pane.minY + 19))
        write(list.detail, in: NSRect(x: pane.minX, y: pane.minY + 36, width: pane.width, height: 16),
              size: 10.5, color: .secondaryLabelColor, align: .left)

        let group = NSRect(x: pane.minX, y: pane.minY + 60, width: pane.width, height: 76)
        fill(group, radius: 8, NSColor.labelColor.withAlphaComponent(0.04))
        outline(group, radius: 8, .separatorColor)
        let parraRow = NSRect(x: group.minX, y: group.minY, width: group.width, height: 38)
        draw(NSApp.applicationIconImage, in: NSRect(x: parraRow.minX + 10, y: parraRow.midY - 11, width: 22, height: 22))
        write("Parra", in: NSRect(x: parraRow.minX + 40, y: parraRow.minY, width: 120, height: parraRow.height), size: 12, weight: .medium, align: .left)
        NSColor.separatorColor.setFill()
        NSRect(x: group.minX + 10, y: parraRow.maxY, width: group.width - 20, height: 1).fill()
        let otherRow = NSRect(x: group.minX, y: parraRow.maxY, width: group.width, height: 38)
        fill(NSRect(x: otherRow.minX + 10, y: otherRow.midY - 11, width: 22, height: 22), radius: 5, NSColor.labelColor.withAlphaComponent(0.12))
        fill(NSRect(x: otherRow.minX + 40, y: otherRow.midY - 4, width: 90, height: 8), radius: 4, NSColor.labelColor.withAlphaComponent(0.1))
        toggle(NSRect(x: otherRow.maxX - 50, y: otherRow.midY - 10, width: 36, height: 20), on: 0, dimmed: true)

        let switchRect = NSRect(x: parraRow.maxX - 50, y: parraRow.midY - 10, width: 36, height: 20)
        let on = granted ? 1 : eased(phase(t, 1.85, 2.1)) * (1 - phase(t, 5.3, 5.5))
        toggle(switchRect, on: on)
        badge(3, at: NSPoint(x: switchRect.minX - 16, y: switchRect.midY))
        if !granted && on == 0 { pulse(switchRect, radius: 10, at: t) }

        let buttons = NSRect(x: group.minX, y: group.maxY + 8, width: 44, height: 20)
        fill(buttons, radius: 5, NSColor.labelColor.withAlphaComponent(0.06))
        write("+", in: NSRect(x: buttons.minX, y: buttons.minY, width: 22, height: 20), size: 13, color: .secondaryLabelColor)
        write("−", in: NSRect(x: buttons.midX, y: buttons.minY, width: 22, height: 20), size: 13, color: .secondaryLabelColor)

        if granted {
            write(list.done, in: NSRect(x: group.maxX - 160, y: group.maxY + 8, width: 160, height: 20),
                  size: 11.5, weight: .semibold, color: .systemGreen, align: .right)
        } else {
            let target = NSPoint(x: switchRect.midX + 4, y: switchRect.midY + 3)
            let start = NSPoint(x: frame.maxX + 30, y: frame.maxY + 24)
            pointer(at: mix(start, target, eased(phase(t, 0.4, 1.6))))
            ripple(at: target, phase(t, 1.8, 2.4))
        }
    }
}

/// The shortcut keys being held, the waveform while you talk, and where Parra's menu lives.
final class ShortcutScene: Scene {
    private let shortcut: Shortcut

    init(shortcut: Shortcut) {
        self.shortcut = shortcut
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var loop: Double { 6 }
    override var restingTime: Double { 2 }

    override func drawScene(at t: Double) {
        // Menu bar
        let bar = NSRect(x: 0, y: 0, width: bounds.width, height: 26)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        bar.fill()
        var x: CGFloat = 18
        for (index, item) in ["Notes", "File", "Edit", "View"].enumerated() {
            write(item, in: NSRect(x: x, y: bar.minY, width: 60, height: bar.height), size: 11.5, weight: index == 0 ? .bold : .regular, align: .left)
            x += textWidth(item, size: 11.5, weight: index == 0 ? .bold : .regular) + 16
        }
        write("Tue 9:41", in: NSRect(x: bar.maxX - 76, y: bar.minY, width: 62, height: bar.height), size: 11.5, align: .right)
        draw(symbol("battery.100", size: 13), in: NSRect(x: bar.maxX - 112, y: bar.midY - 7, width: 26, height: 14), tint: .labelColor)
        draw(symbol("wifi", size: 12), in: NSRect(x: bar.maxX - 140, y: bar.midY - 7, width: 16, height: 14), tint: .labelColor)
        let parra = NSRect(x: bar.maxX - 178, y: bar.minY + 3, width: 26, height: 20)
        fill(parra, radius: 5, NSColor.labelColor.withAlphaComponent(0.12))
        pulse(parra, radius: 5, at: t)
        draw(Bundle.main.image(forResource: "MenuBarMic") ?? symbol("mic.fill", size: 13), in: parra.insetBy(dx: 5, dy: 2), tint: .labelColor)
        write("↑ Parra’s menu", in: NSRect(x: parra.midX - 8, y: bar.maxY + 6, width: 140, height: 16), size: 11, weight: .medium,
              color: .secondaryLabelColor, align: .left)

        // Keys
        let capsLock = shortcut.usesCapsLock
        let held = capsLock ? (t > 0.6 && t < 0.9) || (t > 3.0 && t < 3.3) : t > 0.6 && t < 3.2
        let recording = t > 0.8 && t < 3.2
        keycaps(shortcut.keycaps, center: NSPoint(x: bounds.midX, y: 92), height: 50, pressed: held, maxWidth: 360)
        let caption: String
        if t < 0.6 { caption = "Click into a text box, then…" }
        else if recording { caption = capsLock ? "Tap, talk, then tap again" : "Keep holding while you talk" }
        else { caption = capsLock ? "Tapped again: Parra types your words" : "Let go: Parra types your words" }
        write(caption, in: NSRect(x: 0, y: 128, width: bounds.width, height: 18), size: 12, weight: .medium, color: .secondaryLabelColor)

        // The on-screen indicator
        if recording {
            indicator(center: NSPoint(x: bounds.midX, y: 172), width: 176, levels: (0..<21).map { voice($0, t) })
        } else if t >= 3.2 && t < 4.0 {
            indicator(center: NSPoint(x: bounds.midX, y: 172), width: 176, levels: [], message: "Transcribing…")
        }
    }
}

/// Terminal with the command to run, or the finished connection once a harness is ready.
final class HarnessScene: Scene {
    enum Step {
        case command(String, note: String)
        /// What turns speech into text, and how it connects.
        case ready(String, detail: String)
    }

    private let step: Step

    init(step: Step) {
        self.step = step
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var loop: Double { 6 }
    override var restingTime: Double { 4 }

    override func drawScene(at t: Double) {
        switch step {
        case let .command(command, note): terminal(command, note: note, at: t)
        case let .ready(name, detail): connected(name, detail: detail, at: t)
        }
    }

    private func terminal(_ command: String, note: String, at t: Double) {
        let frame = NSRect(x: bounds.midX - 250, y: bounds.midY - 80, width: 500, height: 160)
        shadowed { self.fill(frame, radius: 10, NSColor(calibratedWhite: 0.11, alpha: 1)) }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).addClip()
        NSColor(calibratedWhite: 0.2, alpha: 1).setFill()
        NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 26).fill()
        NSGraphicsContext.restoreGraphicsState()
        outline(frame, radius: 10, NSColor(calibratedWhite: 1, alpha: 0.12))
        trafficLights(at: NSPoint(x: frame.minX + 16, y: frame.minY + 13))
        write("Terminal", in: NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 26), size: 11, weight: .semibold,
              color: NSColor(calibratedWhite: 1, alpha: 0.6))

        let prompt = "~ % "
        let typed = phase(t, 0.5, 2.6)
        let shown = String(command.prefix(Int((typed * CGFloat(command.count)).rounded(.down))))
        let line = NSRect(x: frame.minX + 16, y: frame.minY + 42, width: frame.width - 32, height: 18)
        let green = NSColor(calibratedRed: 0.5, green: 0.85, blue: 0.55, alpha: 1)
        write(prompt, in: line, size: 12, color: green, align: .left, mono: true)
        let promptWidth = textWidth(prompt, size: 12, mono: true)
        write(shown, in: NSRect(x: line.minX + promptWidth, y: line.minY, width: line.width - promptWidth, height: line.height),
              size: 12, color: .white, align: .left, mono: true)
        if typed < 1 || Int(t * 2.4) % 2 == 0 {
            let caretX = line.minX + promptWidth + textWidth(shown, size: 12, mono: true) + 1
            NSColor(calibratedWhite: 0.9, alpha: 1).setFill()
            NSRect(x: caretX, y: line.minY + 2, width: 7, height: 14).fill()
        }
        if t > 2.8 {
            write("# " + note, in: NSRect(x: line.minX, y: line.maxY + 10, width: line.width, height: 18), size: 12,
                  color: NSColor(calibratedWhite: 1, alpha: 0.45), align: .left, mono: true)
        }
        let keys = NSRect(x: frame.maxX - 196, y: frame.maxY - 50, width: 180, height: 34)
        let pasting = t > 0.2 && t < 0.5
        let returning = t > 2.8 && t < 3.1
        keycap("⌘", in: NSRect(x: keys.minX, y: keys.minY, width: 38, height: 34), pressed: pasting, dark: true)
        keycap("V", in: NSRect(x: keys.minX + 44, y: keys.minY, width: 34, height: 34), pressed: pasting, dark: true)
        keycap("return", in: NSRect(x: keys.minX + 96, y: keys.minY, width: 84, height: 34), pressed: returning, dark: true)
    }

    private func connected(_ name: String, detail: String, at t: Double) {
        let y = bounds.midY - 12
        let nodes = [bounds.midX - 190, bounds.midX, bounds.midX + 190]
        NSColor.separatorColor.setStroke()
        for index in 0..<2 {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: nodes[index] + 54, y: y))
            line.line(to: NSPoint(x: nodes[index + 1] - 54, y: y))
            line.lineWidth = 2
            line.setLineDash([4, 5], count: 2, phase: 0)
            line.stroke()
            let travel = CGFloat((t * 0.6 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1))
            let dotX = nodes[index] + 54 + (nodes[index + 1] - nodes[index] - 108) * travel
            fill(NSRect(x: dotX - 4, y: y - 4, width: 8, height: 8), radius: 4, .controlAccentColor)
        }
        let mic = NSRect(x: nodes[0] - 34, y: y - 34, width: 68, height: 68)
        fill(mic, radius: 34, .controlBackgroundColor)
        outline(mic, radius: 34, .separatorColor)
        draw(symbol("mic.fill", size: 24), in: mic.insetBy(dx: 20, dy: 18), tint: .labelColor)

        let card = NSRect(x: nodes[1] - 62, y: y - 32, width: 124, height: 64)
        shadowed(blur: 8, alpha: 0.12) { self.fill(card, radius: 12, .controlBackgroundColor) }
        outline(card, radius: 12, .separatorColor)
        write(name, in: NSRect(x: card.minX, y: card.minY + 10, width: card.width, height: 22), size: 13, weight: .semibold)
        write(detail, in: NSRect(x: card.minX, y: card.minY + 34, width: card.width, height: 16), size: 11, color: .systemGreen)
        checkmark(center: NSPoint(x: card.maxX - 4, y: card.minY + 4), size: 22)

        let field = NSRect(x: nodes[2] - 60, y: y - 17, width: 120, height: 34)
        textField(field, text: "Hello, world", caret: Int(t * 2.4) % 2 == 0)

        let captions = ["Your voice", "Turns it into text", "Typed at your cursor"]
        for (index, caption) in captions.enumerated() {
            write(caption, in: NSRect(x: nodes[index] - 80, y: y + 46, width: 160, height: 18), size: 12, weight: .medium, color: .secondaryLabelColor)
        }
    }
}

// MARK: - Drawing helpers

extension Scene {
    func fill(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    func outline(_ rect: NSRect, radius: CGFloat, _ color: NSColor, width: CGFloat = 1) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
        path.lineWidth = width
        path.stroke()
    }

    private func font(_ size: CGFloat, _ weight: NSFont.Weight, mono: Bool) -> NSFont {
        mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }

    func textWidth(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = false) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font(size, weight, mono: mono)]).width)
    }

    /// Draws text vertically centred in `rect`.
    func write(_ string: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
               align: NSTextAlignment = .center, mono: Bool = false, wrap: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        let font = self.font(size, weight, mono: mono)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let text = string as NSString
        let height = wrap
            ? ceil(text.boundingRect(with: NSSize(width: rect.width, height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin], attributes: attributes).height)
            : ceil(font.ascender - font.descender + font.leading)
        text.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    func shadowed(blur: CGFloat = 14, alpha: CGFloat = 0.2, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.set()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium))
    }

    /// Draws an image fitted inside `rect`, optionally recoloured (for symbols and template images).
    func draw(_ image: NSImage?, in rect: NSRect, tint: NSColor? = nil) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let fitted = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        guard let tint, let context = NSGraphicsContext.current?.cgContext else {
            image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        context.beginTransparencyLayer(in: fitted, auxiliaryInfo: nil)
        image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        tint.setFill()
        fitted.fill(using: .sourceIn)
        context.endTransparencyLayer()
    }

    func pulse(_ rect: NSRect, radius: CGFloat, at t: Double) {
        let progress = CGFloat(t.truncatingRemainder(dividingBy: 1.4) / 1.4)
        let grow = 2 + progress * 7
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -grow, dy: -grow), xRadius: radius + grow, yRadius: radius + grow)
        ring.lineWidth = 2
        NSColor.controlAccentColor.withAlphaComponent(0.85 * (1 - progress)).setStroke()
        ring.stroke()
    }

    func ripple(at point: NSPoint, _ progress: CGFloat) {
        guard progress > 0, progress < 1 else { return }
        let radius = 4 + progress * 16
        NSColor.controlAccentColor.withAlphaComponent(0.5 * (1 - progress)).setFill()
        NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
    }

    /// The macOS arrow pointer with its tip at `tip`.
    func pointer(at tip: NSPoint) {
        let shape: [(CGFloat, CGFloat)] = [(0, 0), (0, 17), (4.2, 13.2), (7, 19.6), (9.8, 18.4), (7.1, 12.1), (12.4, 12.1)]
        let path = NSBezierPath()
        for (index, point) in shape.enumerated() {
            let corner = NSPoint(x: tip.x + point.0, y: tip.y + point.1)
            if index == 0 { path.move(to: corner) } else { path.line(to: corner) }
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 2.4
        shadowed(blur: 3, alpha: 0.35) {
            NSColor.white.setStroke()
            path.stroke()
        }
        NSColor.black.setFill()
        path.fill()
    }

    func badge(_ number: Int, at center: NSPoint) {
        let rect = NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: rect).fill()
        NSColor.windowBackgroundColor.setStroke()
        let ring = NSBezierPath(ovalIn: rect)
        ring.lineWidth = 1.5
        ring.stroke()
        write("\(number)", in: rect, size: 10.5, weight: .bold, color: .white)
    }

    /// A caption with a step number in front of it.
    func numbered(_ number: Int, _ caption: String, centerX: CGFloat, y: CGFloat, active: Bool) {
        let width = textWidth(caption, size: 12, weight: .medium)
        let left = centerX - (width + 24) / 2
        badge(number, at: NSPoint(x: left + 9, y: y))
        write(caption, in: NSRect(x: left + 24, y: y - 9, width: width + 4, height: 18), size: 12, weight: .medium,
              color: active ? .labelColor : .secondaryLabelColor, align: .left)
    }

    func checkmark(center: NSPoint, size: CGFloat) {
        let rect = NSRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        NSColor.systemGreen.setFill()
        NSBezierPath(ovalIn: rect).fill()
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: rect.minX + size * 0.28, y: rect.minY + size * 0.52))
        tick.line(to: NSPoint(x: rect.minX + size * 0.44, y: rect.minY + size * 0.68))
        tick.line(to: NSPoint(x: rect.minX + size * 0.73, y: rect.minY + size * 0.35))
        tick.lineWidth = max(2, size * 0.09)
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
    }

    /// A finished step: a large symbol with a green tick and a caption.
    func done(_ symbolName: String, _ caption: String) {
        let circle = NSRect(x: bounds.midX - 42, y: bounds.midY - 58, width: 84, height: 84)
        fill(circle, radius: 42, .controlBackgroundColor)
        outline(circle, radius: 42, .separatorColor)
        draw(symbol(symbolName, size: 30), in: circle.insetBy(dx: 24, dy: 22), tint: .labelColor)
        checkmark(center: NSPoint(x: circle.maxX - 10, y: circle.maxY - 10), size: 28)
        write(caption, in: NSRect(x: 0, y: circle.maxY + 14, width: bounds.width, height: 20), size: 14, weight: .semibold)
    }

    func trafficLights(at center: NSPoint) {
        let colours = [
            NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
            NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
            NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1)
        ]
        for (index, colour) in colours.enumerated() {
            colour.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 5 + CGFloat(index) * 16, y: center.y - 5, width: 10, height: 10)).fill()
        }
    }

    func toggle(_ rect: NSRect, on: CGFloat, dimmed: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        if dimmed { NSGraphicsContext.current?.cgContext.setAlpha(0.5) }
        fill(rect, radius: rect.height / 2, on > 0.5 ? .controlAccentColor : NSColor.labelColor.withAlphaComponent(0.18))
        let knob = rect.height - 4
        let x = rect.minX + 2 + (rect.width - knob - 4) * on
        shadowed(blur: 2, alpha: 0.3) {
            self.fill(NSRect(x: x, y: rect.minY + 2, width: knob, height: knob), radius: knob / 2, .white)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func textField(_ rect: NSRect, text: String, caret: Bool) {
        fill(rect, radius: 7, .textBackgroundColor)
        outline(rect, radius: 7, .separatorColor)
        let inner = rect.insetBy(dx: 10, dy: 0)
        write(text, in: inner, size: 12.5, align: .left)
        if caret {
            NSColor.controlAccentColor.setFill()
            NSRect(x: inner.minX + textWidth(text, size: 12.5) + 1, y: rect.midY - 8, width: 1.5, height: 16).fill()
        }
    }

    /// Parra's on-screen indicator: a dark capsule with a waveform, or a short message.
    func indicator(center: NSPoint, width: CGFloat, levels: [CGFloat], message: String? = nil) {
        let rect = NSRect(x: center.x - width / 2, y: center.y - 20, width: width, height: 40)
        shadowed(blur: 8, alpha: 0.25) { self.fill(rect, radius: 20, NSColor(calibratedWhite: 0.1, alpha: 0.98)) }
        outline(rect, radius: 20, NSColor(calibratedWhite: 1, alpha: 0.15))
        if let message {
            write(message, in: rect, size: 11.5, weight: .medium, color: .white)
            return
        }
        NSColor(calibratedRed: 1, green: 0.39, blue: 0.4, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.minX + 14, y: rect.midY - 3, width: 6, height: 6)).fill()
        let count = min(levels.count, Int((width - 44) / 6))
        for index in 0..<count {
            let level = levels[index]
            let height = 4 + level * CGFloat(13 + index % 3 * 3)
            NSColor(calibratedWhite: 1, alpha: 0.45 + level * 0.55).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 30 + CGFloat(index) * 6, y: rect.midY - height / 2, width: 3, height: height),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private static let modifierNames = ["⌃": "control", "⌥": "option", "⇧": "shift", "⌘": "command"]

    func keycap(_ key: String, in rect: NSRect, pressed: Bool, dark: Bool = false) {
        let depth = max(3, rect.height * 0.08)
        let radius = rect.height * 0.16
        let base = NSRect(x: rect.minX, y: rect.minY + depth, width: rect.width, height: rect.height - depth)
        let face = NSRect(x: rect.minX, y: rect.minY + (pressed ? depth * 0.8 : 0), width: rect.width, height: rect.height - depth)
        let faceColor: NSColor = pressed ? .controlAccentColor : dark ? NSColor(calibratedWhite: 0.26, alpha: 1) : .controlBackgroundColor
        let ink: NSColor = pressed || dark ? .white : .labelColor
        fill(base, radius: radius, dark ? NSColor(calibratedWhite: 0.05, alpha: 1) : NSColor.labelColor.withAlphaComponent(0.28))
        fill(face, radius: radius, faceColor)
        if !pressed && !dark { outline(face, radius: radius, NSColor.labelColor.withAlphaComponent(0.14)) }
        if let word = Self.modifierNames[key], face.height >= 36 {
            write(key, in: NSRect(x: face.minX, y: face.minY + face.height * 0.1, width: face.width, height: face.height * 0.5),
                  size: face.height * 0.32, color: ink)
            write(word, in: NSRect(x: face.minX, y: face.minY + face.height * 0.56, width: face.width, height: face.height * 0.34),
                  size: max(8, face.height * 0.2), color: ink.withAlphaComponent(0.75))
        } else {
            write(key, in: face, size: key.count > 1 ? min(13, face.height * 0.32) : face.height * 0.4, weight: .medium, color: ink)
        }
    }

    /// A row of keycaps, shrunk to fit `maxWidth` when needed.
    func keycaps(_ keys: [String], center: NSPoint, height: CGFloat, pressed: Bool, maxWidth: CGFloat) {
        let widths = keys.map { key -> CGFloat in
            if Self.modifierNames[key] != nil { return height * 1.2 }
            if key.count == 1 { return height }
            return max(height * 1.6, textWidth(key, size: min(13, height * 0.32), weight: .medium) + height * 0.8)
        }
        let gap = height * 0.16
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, keys.count - 1))
        let scale = min(1, maxWidth / total)
        var x = center.x - total * scale / 2
        for (key, width) in zip(keys, widths) {
            keycap(key, in: NSRect(x: x, y: center.y - height * scale / 2, width: width * scale, height: height * scale), pressed: pressed)
            x += (width + gap) * scale
        }
    }
}

extension Shortcut {
    /// The keys to draw, one cap each: ⌃, ⌥, Space.
    var keycaps: [String] {
        if usesCapsLock { return ["Caps Lock"] }
        let modifiers = label.prefix { "⌃⌥⇧⌘".contains($0) }.map(String.init)
        let key = String(label.dropFirst(modifiers.count))
        return modifiers + (key.isEmpty ? [] : [key])
    }
}

private func phase(_ t: Double, _ start: Double, _ end: Double) -> CGFloat {
    CGFloat(min(1, max(0, (t - start) / (end - start))))
}

private func eased(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }

private func mix(_ a: NSPoint, _ b: NSPoint, _ amount: CGFloat) -> NSPoint {
    NSPoint(x: a.x + (b.x - a.x) * amount, y: a.y + (b.y - a.y) * amount)
}

/// A lively, made-up voice level for waveform bar `bar` at time `t`.
private func voice(_ bar: Int, _ t: Double) -> CGFloat {
    CGFloat(0.2 + 0.8 * abs(sin(t * 7.3 + Double(bar) * 0.9) * sin(t * 2.9 + Double(bar) * 0.41)))
}
