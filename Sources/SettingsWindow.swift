import AppKit

/// Parra's settings: how speech becomes text, and the shortcut that starts dictation.
/// Quick actions, like History and switching harness, stay in the menu.
final class SettingsWindow: NSObject, NSWindowDelegate {
    struct Hooks {
        var services: () -> ServiceRows.State
        var chooseHarness: (Harness) -> Void
        var useOpenAIKey: () -> Void
        var saveOpenAIKey: (String) -> Bool
        var removeOpenAIKey: () -> Void
        /// The active shortcut, or nil when none could be registered.
        var shortcut: () -> Shortcut?
        var customShortcuts: () -> [Shortcut]
        var selectShortcut: (Shortcut) -> Void
        var recordShortcut: () -> Void
        var removeShortcut: (Shortcut) -> Void
        var updateStatus: () -> UpdateStatus
        var checkForUpdates: () -> Void
        var openReleasePage: (URL) -> Void
    }

    private struct State: Equatable {
        var services: ServiceRows.State
        var shortcut: Shortcut?
        var customShortcuts: [Shortcut]
        var updateStatus: UpdateStatus
    }

    private static let bodyWidth: CGFloat = 500

    let window: NSWindow
    private let hooks: Hooks
    private let body = NSStackView()
    private var state: State?
    private var refresher: Timer?
    private var releasePage: URL?
    private lazy var services = ServiceRows(width: Self.bodyWidth, actions: ServiceRows.Actions(
        chooseHarness: { [unowned self] in self.hooks.chooseHarness($0) },
        useKey: { [unowned self] in self.hooks.useOpenAIKey() },
        saveKey: { [unowned self] in self.hooks.saveOpenAIKey($0) },
        removeKey: { [unowned self] in self.hooks.removeOpenAIKey() },
        changed: { [unowned self] in self.redraw() }
    ))

    init(hooks: Hooks) {
        self.hooks = hooks
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.bodyWidth + 48, height: 400),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Parra Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 10
        body.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(body)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                body.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
                body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24)
            ])
        }
    }

    func show() {
        redraw()
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        guard refresher == nil else { return }
        // Harnesses get installed and signed in from Terminal; follow along while the window is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        refresher = timer
    }

    func windowWillClose(_ notification: Notification) {
        refresher?.invalidate()
        refresher = nil
    }

    private func currentState() -> State {
        State(services: hooks.services(), shortcut: hooks.shortcut(), customShortcuts: hooks.customShortcuts(),
              updateStatus: hooks.updateStatus())
    }

    private func refresh() {
        let next = currentState()
        guard next != state else { return }
        state = next
        render(next)
    }

    /// Redraws even when nothing changed, so a radio button that was clicked but refused snaps back.
    private func redraw() {
        state = nil
        refresh()
    }

    // MARK: - Layout

    private func render(_ state: State) {
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var views: [NSView] = []
        views += section("Transcription", "Claude Code and Codex are free with your subscription.")
        views += services.harnessRows(state.services)
        views += services.keyRows(state.services)
        views.append(spacer())
        views += section("Shortcut", "Hold a shortcut while you talk, or tap Caps Lock to start and stop.")
        views.append(shortcutCard(state))
        views.append(button("Record New Shortcut…", #selector(recordShortcut)))
        views.append(spacer())
        views += section("Updates", "Parra installs new versions by itself when you're not dictating.")
        views.append(updateCard(state.updateStatus))
        views.forEach(body.addArrangedSubview)
        fitWindow()
    }

    private func shortcutCard(_ state: State) -> NSView {
        var lines: [NSView] = []
        for choice in Shortcut.holdOptions + state.customShortcuts {
            let trailing: NSView = choice.isBuiltIn
                ? caption("Hold to talk")
                : removeButton(for: choice)
            lines.append(shortcutLine(choice, active: state.shortcut, trailing: trailing))
        }
        lines.append(shortcutLine(.capsLock, active: state.shortcut, trailing: caption("Tap to start, tap to send")))
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        lines.forEach { $0.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        let card = Card(column, padding: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: Self.bodyWidth).isActive = true
        return card
    }

    private func updateCard(_ status: UpdateStatus) -> NSView {
        let version = NSTextField(labelWithString: "Parra " + ReleaseUpdates.versionLabel())
        version.font = .systemFont(ofSize: 13, weight: .semibold)
        let detail = caption(status.label)
        let text = NSStackView(views: [version, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let line = NSStackView()
        line.addView(text, in: .leading)
        switch status {
        case .unavailable:
            break
        case .installFailed(let page):
            releasePage = page
            line.addView(smallButton("Download…", #selector(openReleasePage)), in: .trailing)
        default:
            let check = smallButton("Check Now", #selector(checkForUpdates))
            check.isEnabled = !status.isBusy
            line.addView(check, in: .trailing)
        }
        let card = Card(line, padding: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: Self.bodyWidth).isActive = true
        return card
    }

    private func shortcutLine(_ choice: Shortcut, active: Shortcut?, trailing: NSView) -> NSView {
        let radio = ShortcutRadio(radioButtonWithTitle: choice.label, target: self, action: #selector(selectShortcut(_:)))
        radio.shortcut = choice
        radio.font = .systemFont(ofSize: 13, weight: .semibold)
        radio.state = choice == active ? .on : .off
        let line = NSStackView()
        line.addView(radio, in: .leading)
        line.addView(trailing, in: .trailing)
        return line
    }

    private func removeButton(for choice: Shortcut) -> NSButton {
        let remove = ShortcutButton(title: "Remove", target: self, action: #selector(removeShortcut(_:)))
        remove.shortcut = choice
        remove.bezelStyle = .rounded
        remove.controlSize = .small
        return remove
    }

    /// Keeps the top edge in place and fits the window to its contents.
    private func fitWindow() {
        body.layoutSubtreeIfNeeded()
        let height = 22 + ceil(body.fittingSize.height) + 24
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.bodyWidth + 48, height: height))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    // MARK: - Actions

    @objc private func selectShortcut(_ sender: ShortcutRadio) {
        guard let choice = sender.shortcut else { return }
        hooks.selectShortcut(choice)
        redraw()
    }

    @objc private func removeShortcut(_ sender: ShortcutButton) {
        guard let choice = sender.shortcut else { return }
        hooks.removeShortcut(choice)
        redraw()
    }

    @objc private func checkForUpdates() {
        hooks.checkForUpdates()
        redraw()
    }

    @objc private func openReleasePage() {
        if let releasePage { hooks.openReleasePage(releasePage) }
    }

    @objc private func recordShortcut() {
        hooks.recordShortcut()
        redraw()
    }

    // MARK: - Building blocks

    private func section(_ title: String, _ detail: String) -> [NSView] {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        return [heading, caption(detail)]
    }

    private func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func smallButton(_ title: String, _ action: Selector) -> NSButton {
        let button = button(title, action)
        button.controlSize = .small
        return button
    }

    private func spacer() -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 6).isActive = true
        return view
    }
}

private final class ShortcutRadio: NSButton {
    var shortcut: Shortcut?
}

private final class ShortcutButton: NSButton {
    var shortcut: Shortcut?
}
