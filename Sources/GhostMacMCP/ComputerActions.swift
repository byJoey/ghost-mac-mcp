import Foundation
import CoreGraphics

/// 只缓存上一帧的坐标系和目标，不保存 JPEG。实例由 MCP 工具串行队列独占。
final class ComputerActions {
    typealias Object = [String: Any]
    struct Frame {
        let id: String
        let window: WindowInfo
        let bounds: CGRect
        let width: Int
        let height: Int
        let limit: Int
        let timestamp: TimeInterval
        let generation: UInt64

        func matches(_ current: WindowInfo, now: TimeInterval) -> Bool {
            now >= timestamp && now - timestamp <= 120 && current.pid == window.pid &&
                current.windowId == window.windowId && current.bounds == window.bounds && current.bounds == bounds
        }

        func relativePoint(_ point: Object) throws -> CGPoint {
            guard let x = number(point["x"]), let y = number(point["y"]),
                  x >= 0, x < Double(width), y >= 0, y < Double(height) else {
                throw Problem("Point outside the screenshot. Use image pixels measured from the top-left.", "坐标超出截图范围。请以截图左上角为原点，按像素填写坐标。")
            }
            return CGPoint(x: x * bounds.width / CGFloat(width), y: y * bounds.height / CGFloat(height))
        }
    }

    enum Step {
        case click(CGPoint, String, Int)
        case move(CGPoint)
        case drag([CGPoint])
        case scroll(CGPoint, Int32, Int32)
        case keypress(String)
        case type(String)
        case wait(Int)
        case screenshot
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ english: String, _ chinese: String) { errorDescription = L10n.text(english, chinese) }
    }

    static let definition: Object = {
        let axis: Object = ["type": "number", "minimum": 0]
        let point: [String: Object] = ["x": axis, "y": axis]
        let delta: Object = ["type": "integer", "minimum": -10000, "maximum": 10000]
        func variant(_ kind: String, _ fields: [String: Object] = [:], optional: Set<String> = []) -> Object {
            var fields = fields
            fields["type"] = ["type": "string", "const": kind]
            return ["type": "object", "properties": fields, "required": fields.keys.filter { !optional.contains($0) }.sorted(), "additionalProperties": false]
        }
        var click = point
        click["button"] = ["type": "string", "enum": ["left", "right"]]
        var scroll = point
        scroll["scroll_x"] = delta
        scroll["scroll_y"] = delta
        let variants = [
            variant("click", click, optional: ["button"]), variant("double_click", point), variant("move", point),
            variant("drag", ["path": ["type": "array", "minItems": 2, "maxItems": 64,
                                       "items": ["type": "object", "properties": point, "required": ["x", "y"], "additionalProperties": false]]]),
            variant("scroll", scroll),
            variant("keypress", ["keys": ["type": "array", "minItems": 1, "maxItems": 5, "items": ["type": "string"]]]),
            variant("type", ["text": ["type": "string", "minLength": 1, "maxLength": 2048]]),
            variant("wait", ["ms": ["type": "integer", "minimum": 0, "maximum": 2000, "default": 500]], optional: ["ms"]),
            variant("screenshot")
        ]
        let props: [String: Object] = [
            "capture_id": ["type": "string", "pattern": #"\S"#, "description": "Latest single-use capture_id from screenshot_window or computer_actions. Expires after 120 seconds."],
            "actions": ["type": "array", "minItems": 1, "maxItems": 12, "items": ["oneOf": variants]]
        ]
        return ["name": "computer_actions", "description": "Run ordered actions against the latest screenshot, then return a new screenshot. Use image pixel coordinates. Positive scroll_x/scroll_y means right/down in pixels. A keypress uses keys such as ['cmd','a']. Drag stays inside one native window. Use wait for UI updates. Put screenshot last or omit it. Stop and inspect the new state on errors; do not replay a partial batch.",
                "inputSchema": ["type": "object", "properties": props, "required": ["capture_id", "actions"], "additionalProperties": false] as Object]
    }()

    private var last: Frame?
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func invalidate() { last = nil }

    func screenshot(_ win: WindowInfo, maxDimension: Int, prefix: String = "") -> MCPToolResult {
        last = nil
        let stamp = ControlGate.snapshot()
        switch WindowCapture.captureWindow(window: win, maxDimension: maxDimension) {
        case .failure(let error): return .failure(prefix + L10n.text("Capture failed: ", "截图失败：") + error.localizedDescription)
        case .success(let img):
            let frame = Frame(id: UUID().uuidString, window: win, bounds: img.frame, width: img.imgWidth, height: img.imgHeight,
                              limit: maxDimension, timestamp: Self.now, generation: stamp.generation)
            guard let latest = WindowCapture.resolveWindow(windowId: Int(win.windowId), app: nil),
                  frame.matches(latest, now: Self.now), latest.title == win.title else {
                return .failure(prefix + L10n.text("The window changed during capture. Take a fresh screenshot.", "截图时窗口发生变化，请重新截图。"))
            }
            let scale = String(format: "rel_x=image_x*%.6f, rel_y=image_y*%.6f", img.frame.width / CGFloat(img.imgWidth), img.frame.height / CGFloat(img.imgHeight))
            let mapping = L10n.text("computer_actions: use image pixels. click_window: \(scale).",
                                     "computer_actions 使用截图像素坐标。调用 click_window 时请换算为窗口坐标：\(scale)。")
            let caption = """
            \(prefix)window_id=\(win.windowId) pid=\(win.pid) image=\(img.imgWidth)x\(img.imgHeight) px
            capture_id=\(frame.id)
            \(mapping)
            """
            last = frame
            return .image(base64: img.base64, mimeType: "image/jpeg", caption: caption)
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    /// 先校验完整批次，后面的键名、坐标或参数错了也不执行第一步。
    static func plan(_ raw: Any?, frame: Frame, chromium: Bool) throws -> [Step] {
        guard let actions = raw as? [Object], (1...12).contains(actions.count) else { throw Problem("Expected 1 to 12 actions.", "每批须包含 1 到 12 个操作。") }
        var textUnits = 0, waitBudget = 0
        return try actions.enumerated().map { index, item in
            let invalid = Problem("Invalid or unsupported action at step \(index + 1).", "第 \(index + 1) 步的操作无效或不受支持。")
            func keys(_ allowed: String...) throws {
                guard Set(item.keys).isSubset(of: Set(allowed + ["type"])) else { throw invalid }
            }
            func delta(_ key: String) throws -> Int32 {
                guard let n = number(item[key]), abs(n) <= 10000, let exact = Int32(exactly: n) else { throw invalid }
                return exact
            }
            switch item["type"] as? String {
            case "click":
                try keys("x", "y", "button")
                guard let button = (item["button"] ?? "left") as? String, ["left", "right"].contains(button) else { throw invalid }
                return .click(try frame.relativePoint(item), button, 1)
            case "double_click":
                try keys("x", "y")
                guard !chromium else { throw Problem("Chromium AX does not support double-click. No HID fallback.", "Chromium 的辅助功能不支持双击，不会改用 HID 点击。") }
                return .click(try frame.relativePoint(item), "left", 2)
            case "move":
                try keys("x", "y")
                return .move(try frame.relativePoint(item))
            case "drag":
                try keys("path")
                guard !chromium, let path = item["path"] as? [Object], (2...64).contains(path.count) else { throw invalid }
                return .drag(try path.map { guard $0.count == 2 else { throw invalid }; return try frame.relativePoint($0) })
            case "scroll":
                try keys("x", "y", "scroll_x", "scroll_y")
                return .scroll(try frame.relativePoint(item), try delta("scroll_x"), try delta("scroll_y"))
            case "type":
                try keys("text")
                guard let text = item["text"] as? String, !text.isEmpty else { throw invalid }
                textUnits += text.utf16.count
                guard textUnits <= 2048 else { throw Problem("Batch limit: 2048 UTF-16 units of text.", "每批输入的文本总长不能超过 2048 个 UTF-16 码元。") }
                return .type(text)
            case "keypress":
                try keys("keys")
                guard let names = item["keys"] as? [String], (1...5).contains(names.count),
                      !names.contains(where: { $0.contains("+") || $0.isEmpty }) else { throw invalid }
                let combo = names.joined(separator: "+")
                guard GhostInput.isValidKeyCombo(combo) else { throw invalid }
                return .keypress(combo)
            case "wait":
                try keys("ms")
                guard let n = number(item["ms"] ?? 500), let ms = Int(exactly: n), (0...2000).contains(ms) else { throw invalid }
                waitBudget += ms
                guard waitBudget <= 5000 else { throw Problem("Batch limit: 5000 ms of waiting.", "每批的总等待时间不能超过 5000 毫秒。") }
                return .wait(ms)
            case "screenshot":
                try keys()
                guard index == actions.count - 1 else { throw Problem("A screenshot may only end a batch.", "screenshot 只能放在最后一步。") }
                return .screenshot
            default: throw invalid
            }
        }
    }

    func perform(_ args: Object) -> MCPToolResult {
        guard let frame = last, args["capture_id"] as? String == frame.id,
              frame.generation == ControlGate.snapshot().generation else { return .failure(L10n.text("Stale capture_id. Take a new screenshot_window first.", "capture_id 已失效，请先调用 screenshot_window 重新截图。")) }
        let steps: [Step]
        do { steps = try Self.plan(args["actions"], frame: frame, chromium: GhostInput.isElectronOrChromiumApp(pid: frame.window.pid)) }
        catch { return .failure(error.localizedDescription) }
        last = nil
        let window = frame.window
        StatusBarController.shared.beginActivity(app: window.appName, action: "computer_actions")
        defer { StatusBarController.shared.endActivity() }
        var completed = 0
        do {
            let deadline = Self.now + 15
            func check() throws {
                guard !ControlGate.isBlocked else { throw Problem("Control was paused.", "操控已暂停。") }
                guard Self.now < deadline else { throw Problem("Batch timed out.", "这批操作已超时。") }
                guard let current = WindowCapture.resolveWindow(windowId: Int(window.windowId), app: nil),
                      frame.matches(current, now: Self.now), completed != 0 || current.title == window.title else {
                    throw Problem("Window changed, moved, closed or capture expired. Take a new screenshot.", "窗口状态或位置已变化，或截图已过期。请重新截图。")
                }
            }
            for step in steps {
                try check()
                if completed == 0 { WindowBadgeController.shared.showBadge(for: window, action: "computer_actions") }
                try Self.execute(step, window: window, check: check)
                completed += 1
            }
            try check()
            guard let current = WindowCapture.resolveWindow(windowId: Int(window.windowId), app: nil),
                  frame.matches(current, now: Self.now) else { throw Problem("Window changed before capture.", "截图前窗口已变化。") }
            return screenshot(current, maxDimension: frame.limit, prefix: "completed_actions=\(completed)\n")
        } catch {
            let reminder = L10n.text("Inspect the window before retrying; earlier input is not undone.",
                                      "之前的输入不会撤销，请先检查窗口再重试。")
            return .failure("completed_actions=\(completed)\n\(error.localizedDescription) \(reminder)")
        }
    }

    private static func execute(_ step: Step, window: WindowInfo, check: () throws -> Void) throws {
        switch step {
        case let .click(point, button, count):
            _ = try GhostInput.clickWindow(window: window, x: point.x, y: point.y, relative: true, button: button, clickCount: count, focus: false).get()
        case .type(let text):
            _ = try GhostInput.typeText(pid: window.pid, appName: window.appName, text: text, windowId: window.windowId).get()
        case .keypress(let combo):
            _ = try GhostInput.pressKey(pid: window.pid, appName: window.appName, combo: combo, windowId: window.windowId).get()
        case .wait(let ms):
            var remaining = ms
            while remaining > 0 {
                guard !ControlGate.isBlocked else { throw Problem("Wait cancelled.", "已取消等待。") }
                let part = min(remaining, 25)
                Thread.sleep(forTimeInterval: Double(part) / 1000)
                remaining -= part
            }
        case .screenshot: break
        case .move, .drag, .scroll:
            try pointer(step, window: window, check: check)
        }
    }

    private static func pointer(_ step: Step, window: WindowInfo, check: () throws -> Void) throws {
        guard GhostInput.canRoutePointer else { throw Problem("Window-local event routing unavailable.", "系统无法将鼠标事件单独发送到目标窗口。") }
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .privateState) else {
            throw Problem("Event posting permission required.", "请在系统设置的“隐私与安全性”里为宿主应用开启“辅助功能”，再发送输入事件。")
        }
        func position(_ point: CGPoint) -> CGPoint { CGPoint(x: window.bounds.minX + point.x, y: window.bounds.minY + point.y) }
        func mouse(_ type: CGEventType, _ point: CGPoint) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position(point), mouseButton: .left) else {
                throw Problem("Could not create mouse event.", "无法创建鼠标事件。")
            }
            return event
        }
        func post(_ event: CGEvent) {
            GhostInput.tagEvent(event, window: window)
            event.postToPid(window.pid)
        }
        switch step {
        case .move(let point):
            let event = try mouse(.mouseMoved, point)
            try check()
            post(event)
            VirtualCursorController.shared.animateMove(to: position(point), label: window.appName, pid: window.pid)
        case let .scroll(point, dx, dy):
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0) else {
                throw Problem("Could not create scroll event.", "无法创建滚动事件。")
            }
            event.location = position(point)
            try check()
            guard GhostInput.postScroll(event, source: source, to: window) else { throw Problem("Scroll cancelled.", "已取消滚动。") }
        case .drag(let points):
            guard let start = points.first else { throw Problem("Missing drag start point.", "缺少拖动起点。") }
            let down = try mouse(.leftMouseDown, start), up = try mouse(.leftMouseUp, start)
            try check()
            post(down)
            // 即使用户中途急停，也要在最后一个已发送的位置松开按键。
            defer { post(up) }
            for point in points.dropFirst() {
                Thread.sleep(forTimeInterval: 0.016)
                let event = try mouse(.leftMouseDragged, point)
                try check()
                post(event)
                up.location = position(point)
            }
        default: throw Problem("Expected a pointer action.", "请指定鼠标操作。")
        }
    }
}
