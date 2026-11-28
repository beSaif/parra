import AppKit

final class Indicator: NSView {
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 176, height: 46),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: true
    )
    private var message: String?
    private var levels = Array(repeating: CGFloat(0), count: 21)
    private var hideTask: DispatchWorkItem?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 176, height: 46))
        panel.contentView = self
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String? = nil, dismissAfter: TimeInterval? = nil) {
        hideTask?.cancel()
        self.message = message
        levels = Array(repeating: 0, count: levels.count)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let available = screen.visibleFrame
            let width: CGFloat = message == nil ? 176 : 320
            panel.setFrame(NSRect(x: available.midX - width / 2, y: available.minY + 26, width: width, height: 46), display: false)
        }
        needsDisplay = true
        panel.orderFrontRegardless()
        if let dismissAfter {
            let task = DispatchWorkItem { [weak self] in self?.hide() }
            hideTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + dismissAfter, execute: task)
        }
    }

    func append(_ level: CGFloat) {
        levels.removeFirst()
        levels.append(level)
        needsDisplay = true
    }

    func hide() {
        hideTask?.cancel()
        panel.orderOut(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.10, alpha: 0.98).setFill()
        let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 23, yRadius: 23)
        capsule.fill()
        NSColor(calibratedWhite: 1, alpha: 0.15).setStroke()
        capsule.stroke()
        if let message {
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let size = (message as NSString).size(withAttributes: style)
            (message as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: style)
            return
        }
        NSColor(calibratedRed: 1, green: 0.39, blue: 0.40, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: bounds.midY - 3, width: 6, height: 6)).fill()
        for (index, level) in levels.enumerated() {
            let height = 4 + level * CGFloat(17 + index % 3 * 4)
            NSColor(calibratedWhite: 1, alpha: 0.45 + level * 0.55).setFill()
            NSBezierPath(roundedRect: NSRect(x: 33 + CGFloat(index) * 6, y: bounds.midY - height / 2, width: 3, height: height), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
