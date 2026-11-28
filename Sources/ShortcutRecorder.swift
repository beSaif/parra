import AppKit
import Carbon

struct Shortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let label: String

    static let initial = Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥Space")
    static let f8 = Shortcut(code: UInt32(kVK_F8), modifiers: 0, label: "F8")
    static let capsLock = Shortcut(code: UInt32(kVK_CapsLock), modifiers: 0, label: "Caps Lock")
    static let holdOptions = [initial, f8]
    static let builtIns = holdOptions + [capsLock]

    var usesCapsLock: Bool { self == Self.capsLock }
    var isBuiltIn: Bool { Self.builtIns.contains(self) }
    var readyHint: String { usesCapsLock ? "Tap Caps Lock to dictate · tap again to send" : "Hold " + label + " to dictate" }
    var tooShortHint: String { usesCapsLock ? "Tap Caps Lock, speak, then tap it again" : "Hold " + label + " while you speak" }

    // Two shortcuts match when they use the same keys, whatever their labels say.
    static func == (lhs: Shortcut, rhs: Shortcut) -> Bool {
        lhs.code == rhs.code && lhs.modifiers == rhs.modifiers
    }

    enum Capture {
        case valid(Shortcut)
        case invalid(label: String?, reason: String)
    }

    private static let keyNames: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return", UInt32(kVK_ANSI_KeypadEnter): "Enter",
        UInt32(kVK_Tab): "Tab", UInt32(kVK_Delete): "Delete", UInt32(kVK_ForwardDelete): "⌦",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_Home): "Home", UInt32(kVK_End): "End", UInt32(kVK_PageUp): "Page Up", UInt32(kVK_PageDown): "Page Down"
    ]

    private static let functionKeys: [UInt32: String] = {
        let codes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                     kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        return Dictionary(uniqueKeysWithValues: codes.enumerated().map { (UInt32($0.element), "F" + String($0.offset + 1)) })
    }()

    static func modifiers(from flags: NSEvent.ModifierFlags) -> (carbon: UInt32, symbols: String) {
        let bindings: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
            (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        var carbon: UInt32 = 0
        var symbols = ""
        for (flag, mask, symbol) in bindings where flags.contains(flag) {
            carbon |= UInt32(mask)
            symbols += symbol
        }
        return (carbon, symbols)
    }

    static func capture(_ event: NSEvent) -> Capture {
        let (modifiers, prefix) = Self.modifiers(from: event.modifierFlags)
        let code = UInt32(event.keyCode)
        if let name = functionKeys[code] {
            return .valid(Shortcut(code: code, modifiers: modifiers, label: prefix + name))
        }
        // Label the key as printed, without Shift or Option changing it (⌃⇧2, not ⌃⇧@).
        let base = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        let key: String
        if let name = keyNames[code] {
            key = name
        } else {
            key = base.uppercased()
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
                    && !(0xE000...0xF8FF).contains($0.value)
            }) else { return .invalid(label: nil, reason: "Parra can’t use that key. Try another one.") }
        }
        let label = prefix + key
        let strong = modifiers & UInt32(controlKey | optionKey | cmdKey)
        if strong == 0 {
            return .invalid(label: label, reason: "On its own, that key would type while you talk. Add Control, as in ⌃⌥D.")
        }
        if strong == UInt32(cmdKey) {
            return .invalid(label: label, reason: "Apps use ⌘ shortcuts, like ⌘C for Copy. Add Control or Option.")
        }
        if strong == UInt32(optionKey) {
            return .invalid(label: label, reason: "⌥ with a key types characters like é. Add Control or Command.")
        }
        return .valid(Shortcut(code: code, modifiers: modifiers, label: label))
    }

    /// A reason the shortcut can't be used, or nil when it's free.
    static func conflict(with shortcut: Shortcut) -> String? {
        if usedBySystem(shortcut) {
            return "macOS already uses " + shortcut.label + ". Pick another, or turn it off in Keyboard Shortcuts."
        }
        var probe: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x50617272, id: 2)
        guard RegisterEventHotKey(shortcut.code, shortcut.modifiers, id, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &probe) == noErr, let probe else {
            return "Another app already uses " + shortcut.label + ". Try another one."
        }
        UnregisterEventHotKey(probe)
        return nil
    }

    private static func usedBySystem(_ shortcut: Shortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        // Entries report modifiers either as Carbon masks or as NSEvent flags.
        let masks: [(carbon: Int, flags: Int)] = [
            (cmdKey, 1 << 20), (shiftKey, 1 << 17), (optionKey, 1 << 19), (controlKey, 1 << 18)
        ]
        return entries.contains { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int, code == Int(shortcut.code),
                  let raw = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            let modifiers = masks.reduce(0) { result, mask in
                raw & (mask.carbon | mask.flags) != 0 ? result | mask.carbon : result
            }
            return UInt32(modifiers) == shortcut.modifiers
        }
    }
}

final class ShortcutRecorder: NSPanel, NSWindowDelegate {
    private enum Tone { case waiting, ready, problem }

    private let known: [Shortcut]
    private let keys = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Use Shortcut", target: nil, action: nil)
    private var pending: Shortcut?
    private var selected: Shortcut?
    private var state: (keys: String?, message: String, tone: Tone) = (nil, "Press Esc to cancel.", .waiting)
    private var keyPressedWhileHeld = false
    private var sawCapsLock = false

    init(known: [Shortcut]) {
        self.known = known
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 244),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "New Shortcut"
        isReleasedWhenClosed = false
        delegate = self

        let heading = NSTextField(labelWithString: "Press the keys you want to use")
        heading.font = .boldSystemFont(ofSize: 13)
        let detail = NSTextField(wrappingLabelWithString:
            "Hold them while you talk. Use Control with a key, as in ⌃⌥D, or press a function key or Caps Lock.")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor

        let well = NSBox()
        well.boxType = .custom
        well.titlePosition = .noTitle
        well.cornerRadius = 8
        well.borderWidth = 1
        well.borderColor = .separatorColor
        well.fillColor = .controlBackgroundColor
        well.contentViewMargins = .zero
        keys.alignment = .center
        keys.setAccessibilityLabel("Captured shortcut")
        keys.translatesAutoresizingMaskIntoConstraints = false
        well.contentView?.addSubview(keys)

        message.font = .systemFont(ofSize: 11)
        message.setAccessibilityLabel("Shortcut status")

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelCapture))
        cancel.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(saveCapture)
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.spacing = 10
        buttons.addView(cancel, in: .trailing)
        buttons.addView(saveButton, in: .trailing)

        let content = NSStackView(views: [heading, detail, well, message, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.setCustomSpacing(14, after: detail)
        content.setCustomSpacing(16, after: message)
        content.translatesAutoresizingMaskIntoConstraints = false

        guard let contentView, let wellContent = well.contentView else { return }
        contentView.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            content.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -18),
            detail.widthAnchor.constraint(equalTo: content.widthAnchor),
            well.widthAnchor.constraint(equalTo: content.widthAnchor),
            well.heightAnchor.constraint(equalToConstant: 64),
            message.widthAnchor.constraint(equalTo: content.widthAnchor),
            message.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            buttons.widthAnchor.constraint(equalTo: content.widthAnchor),
            keys.centerXAnchor.constraint(equalTo: wellContent.centerXAnchor),
            keys.centerYAnchor.constraint(equalTo: wellContent.centerYAnchor),
            keys.leadingAnchor.constraint(greaterThanOrEqualTo: wellContent.leadingAnchor, constant: 12)
        ])
        render()
    }

    /// Shows the recorder and returns the chosen shortcut, or nil if the person cancels.
    func run() -> Shortcut? {
        NSApp.activate(ignoringOtherApps: true)
        center()
        makeKeyAndOrderFront(nil)
        NSApp.runModal(for: self)
        orderOut(nil)
        // Pressing Caps Lock here toggles capitals; leave typing the way it was.
        if sawCapsLock { CapsLockKey.turnOff() }
        return selected
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown: capture(event)
        case .keyUp: break
        case .flagsChanged: modifiersChanged(event)
        default: super.sendEvent(event)
        }
    }

    private func capture(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        if event.keyCode == UInt16(kVK_Escape) { return finish(with: nil) }
        let unmodified = event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty
        if unmodified, [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), let pending {
            return finish(with: pending)
        }
        keyPressedWhileHeld = true
        switch Shortcut.capture(event) {
        case .valid(let shortcut):
            consider(shortcut)
        case .invalid(let label, let reason):
            pending = nil
            state = (label, reason, .problem)
        }
        render()
    }

    private func consider(_ shortcut: Shortcut) {
        if let existing = known.first(where: { $0 == shortcut }) {
            pending = existing
            state = (existing.label, "Already in your list. Press Return to switch to it.", .ready)
        } else if let problem = Shortcut.conflict(with: shortcut) {
            pending = nil
            state = (shortcut.label, problem, .problem)
        } else {
            pending = shortcut
            state = (shortcut.label, "Press Return to save it, or press other keys to try again.", .ready)
        }
    }

    private func modifiersChanged(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_CapsLock) {
            sawCapsLock = true
            pending = .capsLock
            state = ("Caps Lock", "Tap to start, tap again to send. While it’s your shortcut, Caps Lock won’t type capitals.", .ready)
            return render()
        }
        let held = Shortcut.modifiers(from: event.modifierFlags).symbols
        if held.isEmpty { keyPressedWhileHeld = false }
        // Keep showing the captured keys while they're released.
        guard !held.isEmpty, !keyPressedWhileHeld else { return render() }
        render(preview: held + " …")
    }

    private func render(preview: String? = nil) {
        let shown = preview ?? state.keys
        if let shown {
            keys.stringValue = shown
            let font = NSFont.systemFont(ofSize: 26, weight: .semibold)
            keys.font = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 26) } ?? font
            keys.textColor = preview == nil && state.tone == .problem ? .secondaryLabelColor : .labelColor
        } else {
            keys.stringValue = "Waiting for keys…"
            keys.font = .systemFont(ofSize: 15)
            keys.textColor = .tertiaryLabelColor
        }
        message.stringValue = preview == nil ? state.message : "Now press a key."
        message.textColor = preview == nil && state.tone == .problem ? .systemRed : .secondaryLabelColor
        saveButton.isEnabled = pending != nil
    }

    @objc private func saveCapture() { if let pending { finish(with: pending) } }
    @objc private func cancelCapture() { finish(with: nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(with: nil)
        return false
    }

    private func finish(with shortcut: Shortcut?) {
        selected = shortcut
        NSApp.stopModal(withCode: shortcut == nil ? .cancel : .OK)
    }
}
