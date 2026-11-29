import AppKit
import AVFoundation

/// Paste works by posting ⌘V, which macOS allows only for apps switched on under Accessibility.
enum PasteAccess {
    static var isGranted: Bool { CGPreflightPostEventAccess() || AXIsProcessTrusted() }

    static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Asks macOS to list Parra under Accessibility, then opens that list, so Parra only needs switching on.
    static func request() {
        if !CGRequestPostEventAccess() { NSWorkspace.shared.open(settings) }
    }
}

/// Live answers to "is this step done?". Replaceable, so the guide can be drawn in any state.
struct SetupProbe {
    var microphone: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }
    var canPaste: () -> Bool = { PasteAccess.isGranted }
    var readiness: (Harness) -> Harness.Readiness = { $0.readiness }

    /// Whether Parra can record, paste, and transcribe.
    var isComplete: Bool {
        microphone() == .authorized && canPaste() && Harness.allCases.contains { readiness($0) == .ready }
    }
}

/// The setup guide: what Parra does, its two permissions, the shortcut, and a check that a harness is ready.
final class Onboarding: NSObject, NSWindowDelegate {
    enum Page: Int, CaseIterable { case welcome, microphone, accessibility, shortcut, harness }

    struct Hooks {
        var shortcut: () -> Shortcut
        var harness: () -> Harness
        var chooseHarness: (Harness) -> Void
        var finish: () -> Void
        var close: () -> Void
    }

    private struct State: Equatable {
        var microphone: AVAuthorizationStatus
        var canPaste: Bool
        var readiness: [Harness: Harness.Readiness]
        var harness: Harness
        var shortcut: Shortcut

        func isReady(_ harness: Harness) -> Bool { readiness[harness] == .ready }
        var anyReady: Bool { Harness.allCases.contains(where: isReady) }
    }

    private static let bodyWidth: CGFloat = 576

    let window: NSWindow
    private(set) var page = Page.welcome
    private let probe: SetupProbe
    private let hooks: Hooks
    private let stage = NSView()
    private let body = NSStackView()
    private let divider = NSBox()
    private let bar = NSStackView()
    private let dots = PageDots(count: Page.allCases.count)
    private let backButton = NSButton(title: "Back", target: nil, action: nil)
    private let nextButton = NSButton(title: "Continue", target: nil, action: nil)
    private var state: State?
    private var refresher: Timer?

    var scene: Scene? { stage.subviews.first as? Scene }

    init(probe: SetupProbe = SetupProbe(), hooks: Hooks) {
        self.probe = probe
        self.hooks = hooks
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 630),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        super.init()
        window.title = "Set Up Parra"
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildLayout()
    }

    func show() {
        go(to: page)
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        guard refresher == nil else { return }
        // Permissions change in System Settings and harnesses get installed in Terminal; follow along.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        refresher = timer
    }

    func go(to page: Page) {
        self.page = page
        state = nil
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        refresher?.invalidate()
        refresher = nil
        stage.subviews.forEach { $0.removeFromSuperview() }
        hooks.close()
    }

    // MARK: - State

    private func currentState() -> State {
        let readiness = page == .harness
            ? Dictionary(uniqueKeysWithValues: Harness.allCases.map { ($0, probe.readiness($0)) })
            : [:]
        return State(microphone: probe.microphone(), canPaste: probe.canPaste(), readiness: readiness,
                     harness: hooks.harness(), shortcut: hooks.shortcut())
    }

    private func refresh() {
        var next = currentState()
        // Default to a harness that works, so a Codex-only Mac doesn't stay set to Claude Code.
        if page == .harness, !next.isReady(next.harness), let ready = Harness.allCases.first(where: next.isReady) {
            hooks.chooseHarness(ready)
            next.harness = ready
        }
        guard next != state else { return }
        let gainedAccess = state.map {
            (!$0.canPaste && next.canPaste) || ($0.microphone != .authorized && next.microphone == .authorized)
        } ?? false
        state = next
        render(next)
        // Coming back from System Settings: bring the guide forward again.
        if gainedAccess, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Layout

    private func buildLayout() {
        guard let content = window.contentView else { return }
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        divider.boxType = .separator
        backButton.bezelStyle = .rounded
        backButton.target = self
        backButton.action = #selector(goBack)
        nextButton.bezelStyle = .rounded
        nextButton.target = self
        nextButton.action = #selector(goNext)
        bar.addView(dots, in: .leading)
        bar.addView(backButton, in: .trailing)
        bar.addView(nextButton, in: .trailing)
        for view in [stage, body, divider, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stage.heightAnchor.constraint(equalToConstant: 210),
            body.topAnchor.constraint(equalTo: stage.bottomAnchor, constant: 22),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 32),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -32),
            body.bottomAnchor.constraint(lessThanOrEqualTo: divider.topAnchor, constant: -24),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -12),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            nextButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96)
        ])
    }

    private func render(_ state: State) {
        stage.subviews.forEach { $0.removeFromSuperview() }
        let scene = makeScene(state)
        scene.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(scene)
        NSLayoutConstraint.activate([
            scene.topAnchor.constraint(equalTo: stage.topAnchor),
            scene.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            scene.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            scene.trailingAnchor.constraint(equalTo: stage.trailingAnchor)
        ])

        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let views = makeBody(state)
        views.forEach(body.addArrangedSubview)
        if let heading = views.first { body.setCustomSpacing(6, after: heading) }

        backButton.isHidden = page == .welcome
        let waiting = (page == .microphone && state.microphone != .authorized) || (page == .accessibility && !state.canPaste)
        switch page {
        case .welcome: nextButton.title = "Get Started"
        case .microphone, .accessibility: nextButton.title = waiting ? "Skip for Now" : "Continue"
        case .shortcut: nextButton.title = "Continue"
        case .harness: nextButton.title = "Finish"
        }
        // While a step waits on an action, Return belongs to that action's button.
        nextButton.keyEquivalent = waiting ? "" : "\r"
        dots.current = page.rawValue
        fitWindow()
    }

    /// Sizes the window to the page so short pages don't leave empty space. The top edge stays put.
    private func fitWindow() {
        body.layoutSubtreeIfNeeded()
        bar.layoutSubtreeIfNeeded()
        let height = 18 + 210 + 22 + ceil(body.fittingSize.height) + 24 + divider.fittingSize.height + 12 + ceil(bar.fittingSize.height) + 14
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 640, height: height))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    @objc private func goNext() {
        guard let next = Page(rawValue: page.rawValue + 1) else {
            hooks.finish()
            window.close()
            return
        }
        go(to: next)
    }

    @objc private func goBack() {
        if let previous = Page(rawValue: page.rawValue - 1) { go(to: previous) }
    }

    // MARK: - Pages

    private func makeScene(_ state: State) -> Scene {
        switch page {
        case .welcome: return WelcomeScene(shortcut: state.shortcut)
        case .microphone:
            // Once denied, macOS won't ask again; the switch is in System Settings.
            if state.microphone == .denied || state.microphone == .restricted { return PrivacyScene(.microphone, granted: false) }
            return MicrophoneScene(granted: state.microphone == .authorized)
        case .accessibility: return PrivacyScene(.accessibility, granted: state.canPaste)
        case .shortcut: return ShortcutScene(shortcut: state.shortcut)
        case .harness:
            if state.anyReady { return HarnessScene(step: .ready(state.harness)) }
            // Show the step closest to working: a sign-in beats an install.
            let candidates = [state.harness] + Harness.allCases.filter { $0 != state.harness }
            if let signedOut = candidates.first(where: { state.readiness[$0] == .signedOut }) {
                return HarnessScene(step: .command(signedOut.signInCommand, note: "a browser opens; sign in there"))
            }
            return HarnessScene(step: .command(state.harness.installCommand, note: "wait for it to finish, then come back"))
        }
    }

    private func makeBody(_ state: State) -> [NSView] {
        let shortcut = state.shortcut
        let hold = shortcut.usesCapsLock ? "Tap Caps Lock" : "Hold \(shortcut.label)"
        switch page {
        case .welcome:
            return [
                heading("Welcome to Parra"),
                paragraph("Hold a shortcut, speak, and let go. Parra types your words where your cursor is."),
                hint("menubar.arrow.up.rectangle", "Parra lives in the menu bar, not the Dock.")
            ]

        case .microphone:
            var views: [NSView] = [heading("Allow the microphone"), paragraph("Parra listens only while you dictate.")]
            switch state.microphone {
            case .authorized:
                views.append(status("checkmark.circle.fill", "Microphone is on.", .systemGreen))
            case .notDetermined:
                views.append(row([button("Allow Microphone", #selector(allowMicrophone), primary: true), caption("Then click Allow.")]))
            default:
                views.append(row([button("Open Settings", #selector(openMicrophoneSettings), primary: true), caption("Switch on Parra.")]))
            }
            return views

        case .accessibility:
            var views: [NSView] = [heading("Allow pasting"), paragraph("Parra needs Accessibility access to type into other apps.")]
            if state.canPaste {
                views.append(status("checkmark.circle.fill", "Parra can paste.", .systemGreen))
                return views
            }
            let modern = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 13, minorVersion: 0, patchVersion: 0))
            views.append(path(modern
                ? ["Privacy & Security", "Accessibility", "Switch on Parra"]
                : ["Security & Privacy → Privacy", "Accessibility", "Unlock, then tick Parra"]))
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            views.append(row([button("Open Settings", #selector(openAccessibility), primary: true), spinner, caption("Waiting…")]))
            let bundle = Bundle.main.bundlePath
            let pick = bundle.hasPrefix("/Applications/") ? "Parra from Applications" : (bundle as NSString).abbreviatingWithTildeInPath
            views.append(caption("Not listed? Click + and choose \(pick). Already on? Remove it with −, then add it again.", wrap: true))
            return views

        case .shortcut:
            return [
                heading(shortcut.usesCapsLock ? "Tap Caps Lock to talk" : "\(hold) to talk"),
                paragraph(shortcut.usesCapsLock ? "Tap again to stop. Your words appear at your cursor."
                                                : "Let go to stop. Your words appear at your cursor."),
                hint("keyboard", "Change it any time from Parra’s menu bar icon.")
            ]

        case .harness:
            let ready = state.anyReady
            var views: [NSView] = [
                heading(ready ? "You’re all set" : "Install Claude Code or Codex"),
                paragraph(ready ? "\(hold) in any app to dictate." : "Parra needs one of them to turn speech into text.")
            ]
            views += Harness.allCases.map { harnessRow($0, state) }
            if !ready {
                views.append(callout("exclamationmark.triangle.fill",
                                     "Parra won’t work until one is installed and signed in. Paste a command into Terminal and press Return.",
                                     .systemOrange))
                views.append(button("Open Terminal", #selector(openTerminal)))
            }
            return views
        }
    }

    private func harnessRow(_ harness: Harness, _ state: State) -> NSView {
        let readiness = state.readiness[harness] ?? .notInstalled
        let radio = NSButton(radioButtonWithTitle: harness.rawValue, target: self, action: #selector(chooseHarness(_:)))
        radio.font = .systemFont(ofSize: 13, weight: .semibold)
        radio.identifier = NSUserInterfaceItemIdentifier(harness.rawValue)
        radio.isEnabled = readiness == .ready
        radio.state = readiness == .ready && state.harness == harness ? .on : .off
        let label: String, colour: NSColor
        switch readiness {
        case .ready: (label, colour) = ("Ready", .systemGreen)
        case .signedOut: (label, colour) = ("Not signed in", .systemOrange)
        case .notInstalled: (label, colour) = ("Not installed", .secondaryLabelColor)
        }
        let badge = NSTextField(labelWithString: label)
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = colour
        let top = NSStackView()
        top.addView(radio, in: .leading)
        top.addView(caption(harness.account), in: .leading)
        top.addView(badge, in: .trailing)
        var lines: [NSView] = [top]
        // Once one harness works, the other needs no instructions.
        if !state.anyReady {
            let command = readiness == .signedOut ? harness.signInCommand : harness.installCommand
            let field = NSTextField(labelWithString: command)
            field.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            field.isSelectable = true
            field.lineBreakMode = .byTruncatingMiddle
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let copy = CopyButton(title: "Copy", target: self, action: #selector(copyCommand(_:)))
            copy.command = command
            copy.bezelStyle = .rounded
            copy.controlSize = .small
            let commandRow = NSStackView()
            commandRow.addView(caption(readiness == .signedOut ? "Sign in:" : "Install:"), in: .leading)
            commandRow.addView(Card(field, padding: NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)), in: .leading)
            commandRow.addView(copy, in: .trailing)
            lines.append(commandRow)
        }
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        lines.forEach { $0.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return fullWidth(Card(column, padding: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)))
    }

    // MARK: - Actions

    @objc private func allowMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { self.refresh() }
        }
    }

    @objc private func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    @objc private func openAccessibility() { PasteAccess.request() }

    @objc private func chooseHarness(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, let harness = Harness(rawValue: name) else { return }
        hooks.chooseHarness(harness)
        refresh()
    }

    @objc private func copyCommand(_ sender: CopyButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.command, forType: .string)
        sender.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak sender] in sender?.title = "Copy" }
    }

    @objc private func openTerminal() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
    }

    // MARK: - Building blocks

    private func heading(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        return label
    }

    private func wrapping(_ text: String, size: CGFloat, colour: NSColor, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size)
        label.textColor = colour
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        return label
    }

    private func paragraph(_ text: String) -> NSView {
        fullWidth(wrapping(text, size: 13, colour: .secondaryLabelColor, width: Self.bodyWidth))
    }

    private func caption(_ text: String, wrap: Bool = false) -> NSTextField {
        guard wrap else {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = .secondaryLabelColor
            return label
        }
        return wrapping(text, size: 11.5, colour: .secondaryLabelColor, width: Self.bodyWidth)
    }

    private func symbolView(_ name: String, _ colour: NSColor, size: CGFloat = 15) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium))
        let view = NSImageView(image: image ?? NSImage())
        view.contentTintColor = colour
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }

    private func status(_ symbol: String, _ text: String, _ colour: NSColor) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        return row([symbolView(symbol, colour), label])
    }

    private func hint(_ symbol: String, _ text: String) -> NSView {
        let view = NSStackView(views: [symbolView(symbol, .secondaryLabelColor),
                                       wrapping(text, size: 12, colour: .secondaryLabelColor, width: Self.bodyWidth - 26)])
        view.alignment = .top
        view.spacing = 8
        return view
    }

    private func callout(_ symbol: String, _ text: String, _ colour: NSColor) -> NSView {
        let content = NSStackView(views: [symbolView(symbol, colour),
                                          wrapping(text, size: 12.5, colour: .labelColor, width: Self.bodyWidth - 50)])
        content.alignment = .top
        content.spacing = 8
        return fullWidth(Card(content, tint: colour.withAlphaComponent(0.1), border: colour.withAlphaComponent(0.35),
                              padding: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)))
    }

    /// Numbered steps on one line, matching the numbers in the picture above.
    private func path(_ items: [String]) -> NSView {
        let steps = items.enumerated().map { index, text -> NSView in
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 12.5, weight: .medium)
            let step = NSStackView(views: [StepNumber(index + 1), label])
            step.spacing = 6
            return step
        }
        let line = NSStackView(views: steps)
        line.spacing = 18
        return line
    }

    private func row(_ views: [NSView]) -> NSView {
        let row = NSStackView(views: views)
        row.spacing = 10
        return row
    }

    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        if primary { button.keyEquivalent = "\r" }
        return button
    }

    private func fullWidth(_ view: NSView) -> NSView {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: Self.bodyWidth).isActive = true
        return view
    }
}

private final class CopyButton: NSButton {
    var command = ""
}

/// A rounded panel drawn at display time, so its colours follow light and dark mode.
private final class Card: NSView {
    private let tint: NSColor
    private let border: NSColor

    init(_ content: NSView, tint: NSColor = NSColor.labelColor.withAlphaComponent(0.04),
         border: NSColor = .separatorColor, padding: NSEdgeInsets) {
        self.tint = tint
        self.border = border
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.right),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        tint.setFill()
        path.fill()
        border.setStroke()
        path.stroke()
    }
}

private final class StepNumber: NSView {
    private let number: Int

    init(_ number: Int) {
        self.number = number
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let text = "\(number)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }
}

private final class PageDots: NSView {
    private let count: Int
    var current = 0 { didSet { needsDisplay = true } }

    init(count: Int) {
        self.count = count
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(count) * 14, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        for index in 0..<count {
            (index == current ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.2)).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(index) * 14 + 1, y: bounds.midY - 3, width: 6, height: 6)).fill()
        }
    }
}
