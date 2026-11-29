import AppKit
import AVFoundation
import Carbon

private final class Parra: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let microphone = Microphone()
    private let indicator = Indicator()
    private var harness = Harness.claude
    // Created in start(), so the copy that only installs from the disk image never shows one.
    private lazy var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var shortcut = Shortcut.initial
    private var customShortcuts: [Shortcut] = []
    private var hotkey: EventHotKeyRef?
    private var capsLock: CapsLockKey?
    private var eventHandler: EventHandlerRef?
    private var recording: UUID?
    private var requestingMicrophoneAccess = false
    private var isTranscribing = false
    private var pendingDictations: [Dictation] = []
    private var configuringShortcut = false
    private var audio = Data()
    private var peak: CGFloat = 0
    private var history: [String] = []
    private let historyMenu = NSMenu()
    private let releaseUpdates = ReleaseUpdates()
    private var updateTimer: Timer?
    private var availableUpdate: URL?
    private var onboarding: Onboarding?
    private let emptyHistoryItem = NSMenuItem(title: "No transcripts yet", action: nil, keyEquivalent: "")

    private struct Dictation {
        let audio: Data
        let harness: Harness
        let destination: PasteDestination
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard SelfInstall.isRunningFromDiskImage else { return start() }
        // Opened from the disk image: install into Applications and hand over to that copy before
        // taking the shortcut, so the two never compete for it.
        indicator.show("Installing Parra…")
        SelfInstall.install { installed in
            if installed { return NSApp.terminate(nil) }
            self.indicator.hide()
            self.start()
            let alert = NSAlert()
            alert.messageText = "Couldn’t install Parra"
            alert.informativeText = "Drag Parra into your Applications folder, then open it from there."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func start() {
        // macOS remembers a hidden status item per bundle ID. Earlier builds hid it while installing
        // from the disk image, which left the installed copy without an icon, so turn it back on.
        status.isVisible = true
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
        if releaseUpdates != nil {
            checkForUpdates()
            updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
                self?.checkForUpdates()
            }
        }
        harness = defaults.string(forKey: "harness").flatMap(Harness.init(rawValue:)) ?? .claude
        history = Array((defaults.stringArray(forKey: "history") ?? []).prefix(5))
        if history.isEmpty { historyMenu.addItem(emptyHistoryItem) }
        for text in history { historyMenu.addItem(transcriptItem(text)) }
        let saved = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
        customShortcuts = defaults.data(forKey: "customShortcuts")
            .flatMap { try? JSONDecoder().decode([Shortcut].self, from: $0) } ?? []
        // Earlier versions saved a recorded shortcut without listing it. Keep it in the menu.
        if let saved, !saved.isBuiltIn, !customShortcuts.contains(saved) {
            customShortcuts.append(saved)
            saveCustomShortcuts()
        }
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
            if saved?.usesCapsLock == true {
                let fallback = register(.initial) ? " · Using ⌃⌥Space" : ""
                indicator.show("Caps Lock unavailable" + fallback, dismissAfter: 5)
            } else {
                indicator.show("Shortcut unavailable. Choose another in Parra.", dismissAfter: 4)
            }
        }
        let volume = SelfInstall.volumeToEject
        if let volume { SelfInstall.eject(volume) }
        // Walk new people through setup; skip it for anyone already set up. A fresh install checks
        // again, since replacing the app can cost it Accessibility access.
        if volume != nil || !defaults.bool(forKey: "setupComplete") {
            if SetupProbe().isComplete {
                defaults.set(true, forKey: "setupComplete")
                if volume != nil { indicator.show("Parra is installed", dismissAfter: 3) }
            } else {
                showSetup()
            }
        }
    }

    @objc private func showSetup() {
        if onboarding == nil {
            onboarding = Onboarding(hooks: Onboarding.Hooks(
                shortcut: { [unowned self] in self.shortcut },
                harness: { [unowned self] in self.harness },
                chooseHarness: { [unowned self] in self.use($0) },
                finish: { [unowned self] in
                    self.defaults.set(true, forKey: "setupComplete")
                    self.indicator.show(self.shortcut.readyHint, dismissAfter: 3)
                },
                // The window is still closing; release the guide afterwards.
                close: { [weak self] in DispatchQueue.main.async { self?.onboarding = nil } }
            ))
        }
        onboarding?.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateTimer?.invalidate()
        microphone.stop()
        capsLock = nil
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    private func register(_ choice: Shortcut) -> Bool {
        if choice.usesCapsLock {
            if capsLock != nil { return true }
            guard let key = CapsLockKey(onTap: { [weak self] in self?.toggleRecording() }) else { return false }
            if let hotkey { UnregisterEventHotKey(hotkey) }
            hotkey = nil
            capsLock = key
            shortcut = choice
            return true
        }
        if hotkey != nil, choice == shortcut { return true }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x50617272, id: 1)
        guard eventHandler != nil,
              RegisterEventHotKey(choice.code, choice.modifiers, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &next) == noErr,
              let next else { return false }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = next
        capsLock = nil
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

        let active = hotkey != nil || capsLock != nil ? shortcut : nil
        let shortcuts = NSMenu()
        shortcuts.addItem(sectionHeader("Hold to Talk"))
        for choice in Shortcut.holdOptions + customShortcuts {
            shortcuts.addItem(shortcutItem(choice, active: active))
        }
        shortcuts.addItem(.separator())
        shortcuts.addItem(sectionHeader("Tap to Start, Tap to Send"))
        shortcuts.addItem(shortcutItem(.capsLock, active: active))
        shortcuts.addItem(.separator())
        let record = NSMenuItem(title: "Record New Shortcut…", action: #selector(recordShortcut(_:)), keyEquivalent: "")
        record.target = self
        shortcuts.addItem(record)
        if !customShortcuts.isEmpty {
            let removals = NSMenu()
            for choice in customShortcuts {
                let item = NSMenuItem(title: choice.label, action: #selector(removeShortcut(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = choice
                removals.addItem(item)
            }
            addSection("Remove Shortcut", submenu: removals, to: shortcuts)
        }
        addSection(active.map { "Shortcut · " + $0.label } ?? "Shortcut", submenu: shortcuts, to: menu)
        menu.addItem(.separator())
        if !canPaste {
            let item = NSMenuItem(title: "Enable Accessibility for Paste…", action: #selector(openAccessibilitySettings(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = Bundle.main.bundlePath
            menu.addItem(item)
        }
        if let availableUpdate {
            let item = NSMenuItem(title: "Download Update…", action: #selector(openUpdate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = availableUpdate
            menu.addItem(item)
        }
        // Offer the guide only while something is missing; it comes back if access or sign-in is lost.
        if !SetupProbe().isComplete {
            let setup = NSMenuItem(title: "Set Up Parra…", action: #selector(showSetup), keyEquivalent: "")
            setup.target = self
            menu.addItem(setup)
        }
        menu.addItem(withTitle: "Quit Parra", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func checkForUpdates() {
        releaseUpdates?.check { [weak self] url in
            guard let url else { return }
            DispatchQueue.main.async { self?.availableUpdate = url }
        }
    }

    @objc private func openUpdate(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    private func addSection(_ title: String, submenu: NSMenu, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return .sectionHeader(title: title) }
        return NSMenuItem(title: title, action: nil, keyEquivalent: "")
    }

    private func shortcutItem(_ choice: Shortcut, active: Shortcut?) -> NSMenuItem {
        let item = NSMenuItem(title: choice.label, action: #selector(selectShortcut(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.state = choice == active ? .on : .off
        item.toolTip = choice.usesCapsLock
            ? "Tap Caps Lock to start dictating, then tap it again to send. Caps Lock won’t type capitals while it’s selected."
            : "Hold " + choice.label + " while you talk, then let go to send."
        return item
    }

    private var canPaste: Bool { PasteAccess.isGranted }

    @objc private func openAccessibilitySettings(_ sender: NSMenuItem) {
        guard !canPaste else { return }
        let alert = NSAlert()
        alert.messageText = "Turn on Parra in Accessibility"
        alert.informativeText = "Parra needs it to paste. If it’s already on, remove Parra with −, add it again with +, then reopen Parra."
        // Only point at a specific copy when it isn't the usual one in Applications.
        let path = Bundle.main.bundlePath
        if !path.hasPrefix("/Applications/") {
            alert.informativeText += "\n\nAdd this copy: " + (path as NSString).abbreviatingWithTildeInPath
        }
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        PasteAccess.request()
    }

    private func transcriptItem(_ text: String) -> NSMenuItem {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = String(line.prefix(56)) + (line.count > 56 ? "…" : "")
        let item = NSMenuItem(title: title, action: #selector(useTranscript(_:)), keyEquivalent: "")
        item.toolTip = "Paste at your cursor and copy to the clipboard"
        item.target = self
        item.representedObject = text
        return item
    }

    @objc private func selectHarness(_ sender: NSMenuItem) {
        guard !requestingMicrophoneAccess, recording == nil,
              let name = sender.representedObject as? String,
              let choice = Harness(rawValue: name) else { return }
        guard choice.isInstalled else {
            indicator.show(choice.installMessage, dismissAfter: 5)
            return
        }
        use(choice)
    }

    private func use(_ choice: Harness) {
        harness = choice
        defaults.set(choice.rawValue, forKey: "harness")
    }

    @objc private func selectShortcut(_ sender: NSMenuItem) {
        guard !requestingMicrophoneAccess, recording == nil, !configuringShortcut,
              let choice = sender.representedObject as? Shortcut else { return }
        activate(choice)
    }

    @objc private func recordShortcut(_ sender: NSMenuItem) {
        guard !requestingMicrophoneAccess, recording == nil, !configuringShortcut else { return }
        configuringShortcut = true
        // Pause the active hotkey so the recorder sees every key, including the current shortcut.
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        let choice = ShortcutRecorder(known: Shortcut.builtIns + customShortcuts).run()
        configuringShortcut = false
        if let choice, activate(choice) { return }
        if capsLock == nil, !register(shortcut) {
            indicator.show("Shortcut unavailable. Choose another in Parra.", dismissAfter: 4)
        }
    }

    @objc private func removeShortcut(_ sender: NSMenuItem) {
        guard !requestingMicrophoneAccess, recording == nil, !configuringShortcut,
              let choice = sender.representedObject as? Shortcut,
              let index = customShortcuts.firstIndex(of: choice) else { return }
        customShortcuts.remove(at: index)
        saveCustomShortcuts()
        guard hotkey != nil, choice == shortcut else {
            indicator.show("Removed " + choice.label, dismissAfter: 2)
            return
        }
        if let fallback = Shortcut.holdOptions.first(where: register) {
            indicator.show("Removed · " + fallback.readyHint, dismissAfter: 3)
        } else {
            if let hotkey { UnregisterEventHotKey(hotkey) }
            hotkey = nil
            shortcut = .initial
            indicator.show("Removed · Choose a new shortcut in Parra", dismissAfter: 4)
        }
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut")
    }

    @discardableResult
    private func activate(_ choice: Shortcut) -> Bool {
        if choice.usesCapsLock, !CGPreflightListenEventAccess(), !CGRequestListenEventAccess() {
            let alert = NSAlert()
            alert.messageText = "Caps Lock needs Input Monitoring"
            alert.informativeText = "Enable Parra under Privacy & Security → Input Monitoring. If macOS asks you to quit, reopen Parra. Then choose Shortcut → Caps Lock again. Your current shortcut still works."
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
            return false
        }
        guard register(choice) else {
            let message = choice.usesCapsLock ? "Caps Lock unavailable. Check Input Monitoring." : choice.label + " is already in use"
            indicator.show(message, dismissAfter: 4)
            return false
        }
        if !choice.isBuiltIn, !customShortcuts.contains(choice) {
            customShortcuts.append(choice)
            if customShortcuts.count > 5, let oldest = customShortcuts.firstIndex(where: { $0 != choice }) {
                customShortcuts.remove(at: oldest)
            }
            saveCustomShortcuts()
        }
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut")
        indicator.show(shortcut.readyHint, dismissAfter: 2.5)
        return true
    }

    private func saveCustomShortcuts() {
        defaults.set(try? JSONEncoder().encode(customShortcuts), forKey: "customShortcuts")
    }

    /// Copies a History transcript, then pastes it where the cursor was before the menu opened.
    /// Unlike dictation, the text stays on the clipboard afterwards.
    @objc private func useTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        guard canPaste else {
            showDictationStatus("Copied · Enable Accessibility to paste", dismissAfter: 3)
            return
        }
        // The menu has closed by now; give the previous app a moment to make its window key again.
        let paste = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            if !PasteDestination().pasteClipboard() {
                self?.showDictationStatus("Transcript copied", dismissAfter: 1.5)
            }
        }
        RunLoop.main.add(paste, forMode: .common)
    }

    private func toggleRecording() {
        if recording == nil { press() } else { release() }
    }

    private func press() {
        guard !configuringShortcut, !requestingMicrophoneAccess, recording == nil else { return }
        guard harness.isInstalled else {
            indicator.show(harness.installMessage, dismissAfter: 5)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            requestingMicrophoneAccess = true
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.requestingMicrophoneAccess = false
                    self.indicator.show(granted ? self.shortcut.readyHint : "Allow microphone access in System Settings", dismissAfter: 4)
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
            indicator.show(shortcut.tooShortHint, dismissAfter: 2)
            return
        }
        guard peak >= 0.02 else {
            indicator.show("No speech detected", dismissAfter: 2)
            return
        }
        pendingDictations.append(Dictation(audio: captured, harness: harness, destination: PasteDestination()))
        indicator.show("Transcribing…")
        startNextDictation()
    }

    private func startNextDictation() {
        guard !isTranscribing, !pendingDictations.isEmpty else { return }
        isTranscribing = true
        let dictation = pendingDictations.removeFirst()
        DispatchQueue.global(qos: .userInitiated).async {
            dictation.harness.provider.transcribe(dictation.audio) { result in
                // AppKit tracks open menus in a nested run-loop mode.
                CFRunLoopPerformBlock(CFRunLoopGetMain(), [RunLoop.Mode.common.rawValue, RunLoop.Mode.eventTracking.rawValue] as CFArray) {
                    self.finishDictation(result, dictation: dictation)
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private func completeDictation() {
        isTranscribing = false
        startNextDictation()
    }

    private func showDictationStatus(_ message: String, dismissAfter: TimeInterval) {
        guard recording == nil else { return }
        indicator.show(message, dismissAfter: dismissAfter)
    }

    private func finishDictation(_ result: Result<String, Error>, dictation: Dictation) {
        var stillPasting = false
        defer {
            if !stillPasting { completeDictation() }
        }
        do {
            let text = try result.get()
            guard !text.isEmpty else {
                showDictationStatus("No speech detected", dismissAfter: 2)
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
                showDictationStatus("Saved to History · Enable Accessibility in Parra", dismissAfter: 5)
            } else if dictation.destination.paste(text, completion: completeDictation) {
                stillPasting = true
                if recording == nil, pendingDictations.isEmpty { indicator.hide() }
            } else {
                showDictationStatus("Focus changed · Transcript saved to History", dismissAfter: 4)
            }
        } catch let error as VoiceFailure {
            showDictationStatus(error.message, dismissAfter: 5)
        } catch {
            showDictationStatus("Couldn’t reach " + dictation.harness.rawValue, dismissAfter: 4)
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

    /// The app to paste into: still frontmost, and not Parra itself.
    private var target: pid_t? {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return pid
    }

    private static func commandV() -> (CGEvent, CGEvent)? {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }

    /// Pastes the current clipboard into the focused app, leaving the clipboard as it is.
    func pasteClipboard() -> Bool {
        guard let pid = target, case let (down, up)? = Self.commandV() else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    func paste(_ text: String, completion: @escaping () -> Void) -> Bool {
        guard let pid = target else { return false }
        if let focus {
            guard let current = Self.focusedElement(in: pid), CFEqual(focus, current) else { return false }
        }
        guard case let (down, up)? = Self.commandV() else { return false }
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
        down.postToPid(pid)
        up.postToPid(pid)
        // Let the destination consume this paste before another transcript uses the clipboard.
        let restore = Timer(timeInterval: 0.7, repeats: false) { _ in
            if clipboard.changeCount == count {
                clipboard.clearContents()
                if !previous.isEmpty { clipboard.writeObjects(previous) }
            }
            completion()
        }
        RunLoop.main.add(restore, forMode: .common)
        RunLoop.main.add(restore, forMode: .eventTracking)
        return true
    }
}

let app = NSApplication.shared
private let delegate = Parra()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
