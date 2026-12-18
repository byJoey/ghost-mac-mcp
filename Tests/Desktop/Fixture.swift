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
// 从第一帧就在副屏创建，不先在用户桌面显示再移走。
let candidates = NSScreen.screens.filter { screen in
    guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
    return id.uint32Value != CGMainDisplayID() && CGDisplayIsInMirrorSet(id.uint32Value) == 0
        && screen.visibleFrame.width >= 600 && screen.visibleFrame.height >= 450
}
guard let screen = candidates.first(where: { ["GhostMac AI Display", "GhostMac 虚拟副屏"].contains($0.localizedName) }) ?? candidates.first else {
    report(["error": "A separate secondary display is required for this test."])
    exit(0)
}
let rect = NSRect(x: floor(screen.visibleFrame.midX) - 250, y: floor(screen.visibleFrame.midY) - 150, width: 500, height: 300)
let window = NSWindow(contentRect: rect,
                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
let view = InputView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
window.title = "GhostMac 输入测试"
window.contentView = view
window.makeFirstResponder(view)
window.setFrameOrigin(rect.origin)
guard screen.visibleFrame.contains(window.frame) else {
    report(["error": "The window does not fit on the secondary display."])
    exit(0)
}
window.orderBack(nil)
report(["screen": screen.localizedName, "id": window.windowNumber, "pid": getpid(), "top": window.frame.height - 300, "width": window.frame.width])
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
