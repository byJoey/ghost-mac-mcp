import AppKit

// 专用测试窗。只有脚本明确运行时才创建，不在 swift test 或 CI 中操作桌面。
final class InputView: NSView {
    var firstClick: CGPoint?
    var downs = 0, ups = 0, drags = 0
    var scroll: CGFloat = 0
    var text = ""
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        downs += 1
        if firstClick == nil { firstClick = convert(event.locationInWindow, from: nil) }
    }
    override func mouseUp(with event: NSEvent) { ups += 1 }
    override func mouseDragged(with event: NSEvent) { drags += 1 }
    override func scrollWheel(with event: NSEvent) { scroll += event.scrollingDeltaY }
    override func keyDown(with event: NSEvent) {
        text += event.characters ?? ""
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.systemBlue.setFill()
        NSBezierPath(ovalIn: NSRect(x: 70, y: 50, width: 60, height: 60)).fill()
        (text as NSString).draw(at: CGPoint(x: 50, y: 160), withAttributes: [.foregroundColor: NSColor.black])
    }
}

func report(_ object: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: object) {
        FileHandle.standardOutput.write(data + Data([10]))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 30, y: 30, width: 500, height: 300),
                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
let view = InputView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
window.title = "GhostMac input test"
window.contentView = view
window.makeFirstResponder(view)
window.orderBack(nil)
report(["id": window.windowNumber, "pid": getpid(), "top": window.frame.height - 300, "width": window.frame.width])
FileHandle.standardInput.readabilityHandler = { input in
    let data = input.availableData
    DispatchQueue.main.async {
        if data.isEmpty { NSApp.terminate(nil); return }
        if data.first == 82 { window.setContentSize(NSSize(width: 520, height: 320)) }
        report(["down": view.downs, "up": view.ups, "drags": view.drags, "text": view.text,
                "scroll": view.scroll, "x": view.firstClick?.x ?? -1, "y": view.firstClick?.y ?? -1])
    }
}
app.run()
