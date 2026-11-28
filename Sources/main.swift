import AppKit
import AVFoundation
import Carbon

private struct Shortcut: Codable {
    let code: UInt32
    let modifiers: UInt32
    let label: String

    static let initial = Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥Space")
    static let options = [
        initial,
        Shortcut(code: UInt32(kVK_F8), modifiers: 0, label: "F8")
    ]

    static func captured(from event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags
        let bindings: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
            (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        var modifiers: UInt32 = 0
        var prefix = ""
        for (flag, mask, symbol) in bindings where flags.contains(flag) {
            modifiers |= UInt32(mask)
            prefix += symbol
        }
        let characters = event.charactersIgnoringModifiers ?? ""
        let code = UInt32(event.keyCode)
        if characters.unicodeScalars.count == 1, let key = characters.unicodeScalars.first,
           (0xF704...0xF717).contains(key.value) {
            return Shortcut(code: code, modifiers: modifiers, label: prefix + "F" + String(key.value - 0xF703))
        }
        guard modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
        let labels: [UInt32: String] = [
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return",
            UInt32(kVK_Tab): "Tab", UInt32(kVK_Delete): "Delete",
            UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
            UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓"
        ]
        let label = labels[code] ?? characters.uppercased()
        guard !label.isEmpty, labels[code] != nil || label.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0) && !(0xE000...0xF8FF).contains($0.value)
        }) else { return nil }
        return Shortcut(code: code, modifiers: modifiers, label: prefix + label)
    }
}

private final class Parra: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let microphone = Microphone()
    private let indicator = Indicator()
    private var harness = Harness.claude
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var shortcut = Shortcut.initial
    private var hotkey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var recording: UUID?
    private var busy = false
    private var configuringShortcut = false
    private var audio = Data()
    private var peak: CGFloat = 0
    private var history: [String] = []
    private let historyMenu = NSMenu()
    private let emptyHistoryItem = NSMenuItem(title: "No transcripts yet", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mic = Bundle.main.url(forResource: "MenuBarMic", withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) }
        mic?.size = NSSize(width: 18, height: 18)
        mic?.isTemplate = true
        mic?.accessibilityDescription = "Parra"
        status.button?.image = mic ?? NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Parra")
        status.button?.toolTip = "Parra"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        harness = defaults.string(forKey: "harness").flatMap(Harness.init(rawValue:)) ?? .claude
        history = Array((defaults.stringArray(forKey: "history") ?? []).prefix(5))
        if history.isEmpty { historyMenu.addItem(emptyHistoryItem) }
        for text in history { historyMenu.addItem(transcriptItem(text)) }
        let saved = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<Parra>.fromOpaque(context).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { app.press() }
            else { app.release() }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        if !register(saved ?? .initial) {
            indicator.show("Shortcut unavailable. Choose another in Parra.", dismissAfter: 4)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        microphone.stop()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    private func register(_ choice: Shortcut) -> Bool {
        if hotkey != nil, choice.code == shortcut.code, choice.modifiers == shortcut.modifiers { return true }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x50617272, id: 1)
        guard eventHandler != nil,
              RegisterEventHotKey(choice.code, choice.modifiers, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &next) == noErr,
              let next else { return false }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = next
        shortcut = choice
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let harnessMenu = NSMenu()
        for choice in Harness.allCases {
            let title = choice.isInstalled ? choice.rawValue : choice.installMessage
            let item = NSMenuItem(title: title, action: #selector(selectHarness(_:)), keyEquivalent: "")
            item.target = self
            item.state = choice == harness ? .on : .off
            item.representedObject = choice.rawValue
            harnessMenu.addItem(item)
        }
        addSection("Harness", submenu: harnessMenu, to: menu)

        addSection("History", submenu: historyMenu, to: menu)

        let shortcuts = NSMenu()
        for (index, choice) in Shortcut.options.enumerated() {
            let item = NSMenuItem(title: choice.label, action: #selector(selectShortcut(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = hotkey != nil && choice.label == shortcut.label ? .on : .off
            shortcuts.addItem(item)
        }
        let custom = NSMenuItem(title: "Record Shortcut…", action: #selector(recordShortcut(_:)), keyEquivalent: "")
        custom.target = self
        shortcuts.addItem(custom)
        addSection(hotkey == nil ? "Shortcut" : "Shortcut · " + shortcut.label, submenu: shortcuts, to: menu)
        menu.addItem(.separator())
        if !canPaste {
            let item = NSMenuItem(title: "Enable Accessibility for Paste…", action: #selector(openAccessibilitySettings(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = Bundle.main.bundlePath
            menu.addItem(item)
        }
        menu.addItem(withTitle: "Quit Parra", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func addSection(_ title: String, submenu: NSMenu, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    private var canPaste: Bool {
        CGPreflightPostEventAccess() || AXIsProcessTrusted()
    }

    @objc private func openAccessibilitySettings(_ sender: NSMenuItem) {
        guard !canPaste else { return }
        let alert = NSAlert()
        alert.messageText = "Allow Parra to paste transcripts"
        alert.informativeText = "macOS reports no paste access for this running copy:\n\n"
            + Bundle.main.bundlePath
            + "\n\nIf Parra is already enabled, remove that entry and add the app at this path. Then quit and reopen Parra."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !CGRequestPostEventAccess() {
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            NSWorkspace.shared.open(url)
        }
    }

    private func transcriptItem(_ text: String) -> NSMenuItem {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = String(line.prefix(56)) + (line.count > 56 ? "…" : "")
        let item = NSMenuItem(title: title, action: #selector(copyTranscript(_:)), keyEquivalent: "")
        item.toolTip = "Copy transcript"
        item.target = self
        item.representedObject = text
        return item
    }

    @objc private func selectHarness(_ sender: NSMenuItem) {
        guard !busy, recording == nil,
              let name = sender.representedObject as? String,
              let choice = Harness(rawValue: name) else { return }
        guard choice.isInstalled else {
            indicator.show(choice.installMessage, dismissAfter: 5)
            return
        }
        harness = choice
        defaults.set(choice.rawValue, forKey: "harness")
    }

    @objc private func selectShortcut(_ sender: NSMenuItem) {
        guard !busy, recording == nil else { return }
        saveShortcut(Shortcut.options[sender.tag])
    }

    @objc private func recordShortcut(_ sender: NSMenuItem) {
        guard !busy, recording == nil, !configuringShortcut else { return }
        configuringShortcut = true
        defer { configuringShortcut = false }

        let alert = NSAlert()
        alert.messageText = "Record a dictation shortcut"
        alert.informativeText = "Press a function key, or hold Control, Option, or Command and press another key."
        alert.addButton(withTitle: "Cancel")
        var pending: Shortcut?
        var captured: Shortcut?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            if event.type == .keyDown {
                if event.keyCode == UInt16(kVK_Escape) {
                    NSApp.stopModal(withCode: .cancel)
                } else if !event.isARepeat {
                    pending = Shortcut.captured(from: event)
                    if pending == nil { NSSound.beep() }
                }
                return nil
            }
            if let pending, pending.code == UInt32(event.keyCode) {
                captured = pending
                NSApp.stopModal(withCode: .OK)
            }
            return nil
        }
        guard let monitor else { return }
        NSApp.activate(ignoringOtherApps: true)
        _ = alert.runModal()
        NSEvent.removeMonitor(monitor)
        if let captured { saveShortcut(captured) }
    }

    private func saveShortcut(_ choice: Shortcut) {
        guard register(choice) else {
            indicator.show("That shortcut is already in use", dismissAfter: 3)
            return
        }
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut")
        indicator.show("Hold " + shortcut.label + " to dictate", dismissAfter: 2)
    }

    @objc private func copyTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        indicator.show("Transcript copied", dismissAfter: 1.5)
    }

    private func press() {
        guard !configuringShortcut, !busy, recording == nil else { return }
        guard harness.isInstalled else {
            indicator.show(harness.installMessage, dismissAfter: 5)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            busy = true
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.busy = false
                    self.indicator.show(granted ? "Hold " + self.shortcut.label + " to dictate" : "Allow microphone access in System Settings", dismissAfter: 4)
                }
            }
        case .authorized:
            let id = UUID()
            recording = id
            audio.removeAll(keepingCapacity: true)
            peak = 0
            do {
                try microphone.start { [weak self] chunk, level in
                    guard let self, self.recording == id else { return }
                    self.audio.append(chunk)
                    self.peak = max(self.peak, level)
                    self.indicator.append(level)
                    if self.audio.count >= 32_000 * 120 { self.release() }
                }
                indicator.show()
            } catch {
                recording = nil
                indicator.show("Microphone unavailable", dismissAfter: 3)
            }
        default:
            indicator.show("Allow microphone access in System Settings", dismissAfter: 4)
        }
    }

    private func release() {
        guard recording != nil else { return }
        microphone.stop()
        recording = nil
        let captured = audio
        audio = Data()
        guard captured.count >= 9_600 else {
            indicator.show("Hold " + shortcut.label + " while you speak", dismissAfter: 2)
            return
        }
        guard peak >= 0.02 else {
            indicator.show("No speech detected", dismissAfter: 2)
            return
        }
        let destination = PasteDestination()
        busy = true
        indicator.show("Transcribing…")
        let selected = harness
        DispatchQueue.global(qos: .userInitiated).async {
            selected.provider.transcribe(captured) { result in
                // AppKit tracks open menus in a nested run-loop mode.
                CFRunLoopPerformBlock(CFRunLoopGetMain(), [RunLoop.Mode.common.rawValue, RunLoop.Mode.eventTracking.rawValue] as CFArray) {
                    self.finishDictation(result, destination: destination)
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private func finishDictation(_ result: Result<String, Error>, destination: PasteDestination) {
        defer { busy = false }
        do {
            let text = try result.get()
            guard !text.isEmpty else {
                indicator.show("No speech detected", dismissAfter: 2)
                return
            }
            if history.isEmpty { historyMenu.removeItem(emptyHistoryItem) }
            history.insert(text, at: 0)
            historyMenu.insertItem(transcriptItem(text), at: 0)
            if history.count > 5 {
                history.removeLast()
                historyMenu.removeItem(at: historyMenu.numberOfItems - 1)
            }
            defaults.set(history, forKey: "history")
            historyMenu.update()
            if !canPaste {
                indicator.show("Saved to History · Enable Accessibility in Parra", dismissAfter: 5)
            } else if destination.paste(text) {
                indicator.hide()
            } else {
                indicator.show("Focus changed · Transcript saved to History", dismissAfter: 4)
            }
        } catch let error as VoiceFailure {
            indicator.show(error.message, dismissAfter: 5)
        } catch {
            indicator.show("Couldn’t reach " + harness.rawValue, dismissAfter: 4)
        }
    }
}

private struct PasteDestination {
    let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let focus: AXUIElement?

    init() { focus = pid.flatMap { Self.focusedElement(in: $0) } }

    private static func focusedElement(in pid: pid_t) -> AXUIElement? {
        var value: CFTypeRef?
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func paste(_ text: String) -> Bool {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        if let focus {
            guard let current = Self.focusedElement(in: pid), CFEqual(focus, current) else { return false }
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return false }
        let clipboard = NSPasteboard.general
        let previous = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        let count = clipboard.changeCount
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard clipboard.changeCount == count else { return }
            clipboard.clearContents()
            if !previous.isEmpty { clipboard.writeObjects(previous) }
        }
        return true
    }
}

let app = NSApplication.shared
private let delegate = Parra()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
