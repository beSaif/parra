import AppKit

/// The ways Parra can turn speech into text, as rows: the free harnesses, then the optional paid OpenAI key.
/// The setup guide and Settings both draw them from here, so the two always look the same.
final class ServiceRows: NSObject {
    struct State: Equatable {
        var readiness: [Harness: Harness.Readiness]
        var harness: Harness
        /// Dictation goes through the person's own OpenAI key instead of the harness.
        var usesKey: Bool
        var hasKey: Bool

        func isReady(_ harness: Harness) -> Bool { readiness[harness] == .ready }
        var anyReady: Bool { Harness.allCases.contains(where: isReady) }
    }

    struct Actions {
        /// The person picked a free harness, which also stops using the key.
        var chooseHarness: (Harness) -> Void
        var useKey: () -> Void
        /// Saves a pasted key and switches to it. False if the Keychain refused it.
        var saveKey: (String) -> Bool
        /// Offered as Remove Key once a key is saved. Leave it out to hide the button.
        var removeKey: (() -> Void)?
        /// Something changed, so the owner should redraw.
        var changed: () -> Void
    }

    private let width: CGFloat
    private let actions: Actions
    private weak var keyField: KeyField?

    init(width: CGFloat, actions: Actions) {
        self.width = width
        self.actions = actions
    }

    func harnessRows(_ state: State) -> [NSView] {
        Harness.allCases.map { harnessRow($0, state) }
    }

    /// A one-line note that the key is optional and paid, then the OpenAI row.
    func keyRows(_ state: State) -> [NSView] {
        [caption("Optional: dictate faster with your own OpenAI API key. OpenAI bills you for each dictation.", wrap: true),
         keyRow(state)]
    }

    /// Saves whatever is typed in the key field. False only when a typed key couldn't be saved.
    @discardableResult func saveTypedKey() -> Bool {
        guard let field = keyField else { return true }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return true }
        guard actions.saveKey(key) else {
            NSSound.beep()
            return false
        }
        actions.changed()
        return true
    }

    // MARK: - Rows

    private func harnessRow(_ harness: Harness, _ state: State) -> NSView {
        let readiness = state.readiness[harness] ?? .notInstalled
        let radio = NSButton(radioButtonWithTitle: harness.rawValue, target: self, action: #selector(chooseHarness(_:)))
        radio.font = .systemFont(ofSize: 13, weight: .semibold)
        radio.identifier = NSUserInterfaceItemIdentifier(harness.rawValue)
        radio.isEnabled = readiness == .ready
        radio.state = !state.usesKey && readiness == .ready && state.harness == harness ? .on : .off
        let label: String, colour: NSColor
        switch readiness {
        case .ready: (label, colour) = ("Ready", .systemGreen)
        case .signedOut: (label, colour) = ("Not signed in", .systemOrange)
        case .notInstalled: (label, colour) = ("Not installed", .secondaryLabelColor)
        }
        var lines: [NSView] = [top(radio, harness.account, badge(label, colour))]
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
        return card(lines)
    }

    private func keyRow(_ state: State) -> NSView {
        let radio = NSButton(radioButtonWithTitle: "OpenAI API", target: self, action: #selector(useKey))
        radio.font = .systemFont(ofSize: 13, weight: .semibold)
        radio.isEnabled = state.hasKey
        radio.state = state.usesKey ? .on : .off
        var lines: [NSView] = [top(radio, "Your API key · Faster, paid",
                                   badge(state.hasKey ? "Ready" : "Not added", state.hasKey ? .systemGreen : .secondaryLabelColor))]
        if !state.hasKey {
            // Same shape as the install line: label, field, small button.
            let field = KeyField()
            field.placeholderString = "sk-…"
            field.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            field.controlSize = .small
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            keyField = field
            let keyLine = NSStackView()
            keyLine.addView(caption("API key:"), in: .leading)
            keyLine.addView(field, in: .leading)
            keyLine.addView(smallButton("Save", #selector(saveKeyPressed)), in: .trailing)
            lines.append(keyLine)
        } else {
            keyField = nil
            if actions.removeKey != nil {
                let keyLine = NSStackView()
                keyLine.addView(caption("Saved in your Keychain."), in: .leading)
                keyLine.addView(smallButton("Remove Key", #selector(removeKey)), in: .trailing)
                lines.append(keyLine)
            }
        }
        return card(lines)
    }

    // MARK: - Actions

    @objc private func chooseHarness(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, let harness = Harness(rawValue: name) else { return }
        actions.chooseHarness(harness)
        actions.changed()
    }

    @objc private func useKey() {
        actions.useKey()
        actions.changed()
    }

    @objc private func saveKeyPressed() { saveTypedKey() }

    @objc private func removeKey() {
        actions.removeKey?()
        actions.changed()
    }

    @objc private func copyCommand(_ sender: CopyButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.command, forType: .string)
        sender.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak sender] in sender?.title = "Copy" }
    }

    // MARK: - Building blocks

    private func top(_ radio: NSButton, _ detail: String, _ badge: NSView) -> NSView {
        let top = NSStackView()
        top.addView(radio, in: .leading)
        top.addView(caption(detail), in: .leading)
        top.addView(badge, in: .trailing)
        return top
    }

    private func badge(_ text: String, _ colour: NSColor) -> NSTextField {
        let badge = NSTextField(labelWithString: text)
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = colour
        return badge
    }

    private func smallButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    private func caption(_ text: String, wrap: Bool = false) -> NSTextField {
        let label = wrap ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .secondaryLabelColor
        if wrap {
            label.isSelectable = false
            label.preferredMaxLayoutWidth = width
        }
        return label
    }

    private func card(_ lines: [NSView]) -> NSView {
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        lines.forEach { $0.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        let card = Card(column, padding: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
        return card
    }
}

final class CopyButton: NSButton {
    var command = ""
}

/// A rounded panel drawn at display time, so its colours follow light and dark mode.
final class Card: NSView {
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
