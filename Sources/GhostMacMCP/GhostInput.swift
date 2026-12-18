import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

enum GhostInput {
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setWindowLocation: SetWindowLocation? = {
        guard let core = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let function = dlsym(core, "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(function, to: SetWindowLocation.self)
    }()
    static var canRoutePointer: Bool { setWindowLocation != nil && CGEventField(rawValue: 51) != nil }
    private static let chromiumAXLock = NSLock()
    private static var chromiumAXEnabledPids: Set<pid_t> = []

    private static func failure(_ code: Int, _ english: String, _ chinese: String) -> NSError {
        NSError(domain: "GhostMac", code: code, userInfo: [NSLocalizedDescriptionKey: L10n.text(english, chinese)])
    }

    private static var interrupted: NSError {
        failure(409, "Control paused or request cancelled. Some events may already have been delivered.", "操控已暂停或请求已取消。部分输入可能已经送达。")
    }

    private static func safeFrame(_ bounds: CGRect) -> Bool {
        bounds.size.width > 0 && bounds.size.height > 0 &&
        [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy {
            $0.isFinite && $0 >= CGFloat(Int32.min) && $0 <= CGFloat(Int32.max)
        }
    }

    static func checkedPoint(in bounds: CGRect, x: Double, y: Double, relative: Bool) -> CGPoint? {
        guard x.isFinite, y.isFinite, safeFrame(bounds) else { return nil }
        let point = relative ? CGPoint(x: bounds.minX + x, y: bounds.minY + y) : CGPoint(x: x, y: y)
        guard point.x >= bounds.minX, point.x < bounds.maxX, point.y >= bounds.minY, point.y < bounds.maxY else { return nil }
        return point
    }

    static func clickDelivery(_ mode: String, chromium: Bool, clicks: Int, focus: Bool) -> String? {
        guard (1...3).contains(clicks) else { return nil }
        let selected = mode == "auto" ? (chromium ? "ax" : "pid") : mode
        switch selected {
        case "pid", "hid": return selected
        case "ax" where clicks == 1 && !focus: return selected
        default: return nil
        }
    }

    // 重新从 WindowServer 取归属，不按窗口标题或进程名猜测。
    private static func ownsWindow(pid: pid_t, id: CGWindowID, bounds: CGRect? = nil) -> Bool {
        guard id != kCGNullWindowID, pid > 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let item = list.first, item[kCGWindowNumber as String] as? UInt32 == id,
              item[kCGWindowOwnerPID as String] as? Int32 == pid else { return false }
        guard let bounds else { return true }
        guard let dict = item[kCGWindowBounds as String] as? [String: Any] else { return false }
        return CGRect(dictionaryRepresentation: dict as CFDictionary) == bounds
    }

    static func clickWindow(
        window: WindowInfo,
        x: Double,
        y: Double,
        relative: Bool,
        button: String,
        clickCount: Int,
        focus: Bool,
        delivery: String = "auto"
    ) -> Result<[String: Any], Error> {
        guard let mode = clickDelivery(delivery.lowercased(), chromium: isElectronOrChromiumApp(pid: window.pid), clicks: clickCount, focus: focus),
              ["left", "right"].contains(button.lowercased()) else {
            return .failure(failure(400, "Invalid click options. AX (including Electron auto) requires a single click and focus=false.", "点击参数无效。AX 和 Electron 的 auto 模式只支持单击，且须设置 focus=false。"))
        }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        if (focus || mode == "hid") && DisplayPlacement.intersectsCanvas(window.bounds) {
            return .failure(failure(409, "GhostMac display windows accept background input only. Use focus=false without HID.", "虚拟副屏上的窗口只接受后台输入。请设置 focus=false，不要使用 HID。"))
        }
        let isRight = button.lowercased() == "right"
        // 台前调度可能只给出缩略图坐标。AX 路径在精确定位目标窗口后才换算落点。
        if mode == "ax" {
            return clickViaAX(window: window, x: x, y: y, relative: relative, isRight: isRight)
        }
        guard let screenPoint = checkedPoint(in: window.bounds, x: x, y: y, relative: relative) else {
            return .failure(failure(400, "Click point outside the target window.", "点击位置超出目标窗口。"))
        }
        guard CGPreflightPostEventAccess() else { return .failure(failure(403, "Event posting permission required.", "请在系统设置的“隐私与安全性”里为宿主应用开启“辅助功能”，再发送输入事件。")) }
        guard ownsWindow(pid: window.pid, id: window.windowId, bounds: window.bounds) else {
            return .failure(failure(409, "The target window moved or closed.", "目标窗口已移动或关闭。"))
        }
        if focus {
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            guard let app = NSRunningApplication(processIdentifier: window.pid), app.isActive || app.activate() else {
                return .failure(failure(409, "Could not activate target application.", "无法激活目标应用。"))
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
        if mode == "hid" {
            return clickViaHID(window: window, screenPoint: screenPoint, isRight: isRight, clicks: clickCount)
        }
        guard canRoutePointer else { return .failure(failure(501, "Window-local event routing unavailable.", "系统无法将鼠标事件单独发送到目标窗口。")) }
        guard let source = CGEventSource(stateID: .privateState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left) else {
            return .failure(failure(500, "Failed to create mouse event.", "无法创建鼠标事件。"))
        }
        if !focus {
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: window.pid, windowId: window.windowId)
        }
        guard ownsWindow(pid: window.pid, id: window.windowId, bounds: window.bounds) else {
            return .failure(failure(409, "The target window moved or closed.", "目标窗口已移动或关闭。"))
        }
        VirtualCursorController.shared.animateClick(at: screenPoint, label: window.appName, pid: window.pid)
        tagEvent(move, window: window)
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        move.postToPid(window.pid)
        for i in 1...clickCount {
            guard let pair = mousePair(source: source, point: screenPoint, isRight: isRight, count: i) else {
                return .failure(failure(500, "Failed to create mouse event.", "无法创建鼠标事件。"))
            }
            tagEvent(pair.down, window: window)
            tagEvent(pair.up, window: window)
            guard ownsWindow(pid: window.pid, id: window.windowId, bounds: window.bounds) else {
                return .failure(failure(409, "The target window moved or closed.", "目标窗口已移动或关闭。"))
            }
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            pair.down.postToPid(window.pid)
            Thread.sleep(forTimeInterval: 0.025)
            // 已按下的按钮即使急停也必须释放。
            pair.up.postToPid(window.pid)
            if i < clickCount { Thread.sleep(forTimeInterval: 0.04) }
        }
        return .success([
            "ok": true, "method": "CGEventPostToPid", "app": window.appName,
            "pid": Int(window.pid), "window_id": Int(window.windowId),
            "screen_x": Int(screenPoint.x), "screen_y": Int(screenPoint.y), "physical_cursor_moved": false
        ])
    }

    private static func mousePair(source: CGEventSource, point: CGPoint, isRight: Bool, count: Int) -> (down: CGEvent, up: CGEvent)? {
        let button: CGMouseButton = isRight ? .right : .left
        guard let down = CGEvent(mouseEventSource: source, mouseType: isRight ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: point, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: isRight ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button) else { return nil }
        down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        return (down, up)
    }

    static func scrollWindow(
        window: WindowInfo,
        x: Double?,
        y: Double?,
        relative: Bool,
        deltaY: Int32,
        deltaX: Int32
    ) -> Result<[String: Any], Error> {
        guard (x == nil) == (y == nil),
              let point = checkedPoint(in: window.bounds, x: x ?? window.bounds.midX, y: y ?? window.bounds.midY, relative: x != nil && relative) else {
            return .failure(failure(400, "Supply both x and y within the target window or neither.", "请同时提供窗口内的 x 和 y 坐标，或两项都留空。"))
        }
        guard CGPreflightPostEventAccess() else { return .failure(failure(403, "Event posting permission required.", "请在系统设置的“隐私与安全性”里为宿主应用开启“辅助功能”，再发送输入事件。")) }
        guard canRoutePointer else { return .failure(failure(501, "Window-local event routing unavailable.", "系统无法将鼠标事件单独发送到目标窗口。")) }
        guard let source = CGEventSource(stateID: .privateState),
              let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) else {
            return .failure(failure(500, "Failed to create scroll event.", "无法创建滚动事件。"))
        }
        ev.location = point
        guard ownsWindow(pid: window.pid, id: window.windowId, bounds: window.bounds) else {
            return .failure(failure(409, "The target window moved or closed.", "目标窗口已移动或关闭。"))
        }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        guard postScroll(ev, source: source, to: window) else { return .failure(interrupted) }
        VirtualCursorController.shared.animateMove(to: point, label: window.appName, pid: window.pid)
        return .success([
            "ok": true, "method": "CGEventPostToPid", "app": window.appName, "window_id": Int(window.windowId),
            "delta_y": Int(deltaY), "delta_x": Int(deltaX), "physical_cursor_moved": false
        ])
    }

    // 明确手势起止；只有滚轮增量而没有阶段时，平滑滚动软件会二次加速甚至反转方向。
    static func postScroll(_ event: CGEvent, source: CGEventSource, to window: WindowInfo) -> Bool {
        guard let begin = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0),
              let end = begin.copy() else { return false }
        func send(_ ev: CGEvent, phase: CGScrollPhase) {
            ev.location = event.location
            ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            tagEvent(ev, window: window)
            ev.postToPid(window.pid)
        }
        guard !ControlGate.isBlocked else { return false }
        send(begin, phase: .began)
        guard !ControlGate.isBlocked else { send(end, phase: .cancelled); return false }
        send(event, phase: .changed)
        send(end, phase: .ended)
        return true
    }

    private static func keyboardTarget(pid: pid_t, windowId: CGWindowID?, focus: Bool) -> NSError? {
        guard !ControlGate.isBlocked else { return interrupted }
        guard CGPreflightPostEventAccess() else { return failure(403, "Event posting permission required.", "请在系统设置的“隐私与安全性”里为宿主应用开启“辅助功能”，再发送输入事件。") }
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return failure(404, "Target process not running.", "目标进程未运行。")
        }
        guard let id = windowId else { return nil }
        guard ownsWindow(pid: pid, id: id) else { return failure(409, "Window does not belong to the requested process.", "这个窗口不属于指定的进程。") }
        if focus {
            guard !ControlGate.isBlocked else { return interrupted }
            guard SkyLightBridge.shared.makeKeyWindowInBackground(pid: pid, windowId: id) else {
                return failure(409, "Cannot direct keyboard input to this window.", "无法向这个窗口发送键盘输入。")
            }
        }
        return nil
    }

    // 按 CGEvent 支持的 UTF-16 单元分段，边界不能拆开代理对。
    static func chunkEnd(_ units: [UInt16], from start: Int) -> Int {
        let end = min(start + 16, units.count)
        return end < units.count && (0xD800...0xDBFF).contains(units[end - 1]) ? end - 1 : end
    }

    static func typeText(pid: pid_t, appName: String, text: String, windowId: CGWindowID? = nil) -> Result<[String: Any], Error> {
        guard !text.isEmpty else { return .failure(failure(400, "Text is empty.", "输入文本不能为空。")) }
        guard let source = CGEventSource(stateID: .privateState) else {
            return .failure(failure(500, "Failed to create event source.", "无法创建输入事件源。"))
        }
        let utf16 = Array(text.utf16)
        var idx = 0
        while idx < utf16.count {
            let end = chunkEnd(utf16, from: idx)
            var slice = Array(utf16[idx..<end])
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return .failure(failure(500, "Failed to create keyboard event. Text may have been partially typed.", "无法创建键盘事件。部分文字可能已输入。"))
            }
            down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
            if let err = keyboardTarget(pid: pid, windowId: windowId, focus: idx == 0) { return .failure(err) }
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            down.postToPid(pid)
            Thread.sleep(forTimeInterval: 0.01)
            up.postToPid(pid)
            Thread.sleep(forTimeInterval: 0.01)
            idx = end
        }
        return .success(["ok": true, "method": "CGEventPostToPid", "app": appName, "pid": Int(pid), "length": text.count])
    }

    static func isValidKeyCombo(_ combo: String) -> Bool { parseKey(combo) != nil }

    private static func parseKey(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
        let parts = combo.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let keyName = parts.last, let key = keyCodeMap[keyName] else { return nil }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            let flag: CGEventFlags
            switch mod {
            case "cmd", "command": flag = .maskCommand
            case "shift": flag = .maskShift
            case "opt", "alt", "option": flag = .maskAlternate
            case "ctrl", "control": flag = .maskControl
            default: return nil
            }
            guard flags.insert(flag).inserted else { return nil }
        }
        return (key, flags)
    }

    static func pressKey(pid: pid_t, appName: String, combo: String, windowId: CGWindowID? = nil) -> Result<[String: Any], Error> {
        guard let (keyCode, flags) = parseKey(combo) else { return .failure(failure(400, "Invalid key combination.", "组合键无效。")) }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .failure(failure(500, "Failed to create keyboard event.", "无法创建键盘事件。"))
        }
        down.flags = flags
        up.flags = flags
        if let err = keyboardTarget(pid: pid, windowId: windowId, focus: true) { return .failure(err) }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        down.postToPid(pid)
        Thread.sleep(forTimeInterval: 0.02)
        up.postToPid(pid)
        return .success(["ok": true, "method": "CGEventPostToPid", "app": appName, "pid": Int(pid), "key": combo])
    }

    // MARK: - 无障碍读取与操作

    static func getUIElements(
        pid: pid_t,
        roleFilter: String?,
        titleFilter: String?,
        maxDepth: Int,
        maxElements: Int
    ) -> [[String: Any]] {
        let appEl = AXUIElementCreateApplication(pid)
        if isElectronOrChromiumApp(pid: pid) {
            ensureChromiumAccessibility(pid: pid, appEl: appEl)
        }
        var results: [[String: Any]] = []
        var visited = 0
        let maxVisited = 2500
        let deadline = Date().addingTimeInterval(3.0)
        let roleNeedle = roleFilter?.lowercased()
        let titleNeedle = titleFilter?.lowercased()

        func traverse(_ el: AXUIElement, depth: Int) {
            if depth > maxDepth || results.count >= maxElements || visited >= maxVisited || Date() > deadline {
                return
            }
            visited += 1

            let role = axString(el, kAXRoleAttribute) ?? ""
            let title = axString(el, kAXTitleAttribute) ?? ""
            let desc = axString(el, kAXDescriptionAttribute) ?? ""
            let secure = axString(el, kAXSubroleAttribute) == "AXSecureTextField"
            let val = secure ? "" : (axString(el, kAXValueAttribute) ?? "")

            var matches = true
            if let rn = roleNeedle, !rn.isEmpty {
                matches = matches && role.lowercased().contains(rn)
            }
            if let tn = titleNeedle, !tn.isEmpty {
                matches = matches && (title.lowercased().contains(tn) || desc.lowercased().contains(tn) || val.lowercased().contains(tn))
            }

            if matches && (!title.isEmpty || !desc.isEmpty || !val.isEmpty || roleNeedle != nil) {
                var entry: [String: Any] = ["role": role]
                if !title.isEmpty { entry["title"] = String(title.prefix(160)) }
                if !desc.isEmpty && desc != title { entry["description"] = String(desc.prefix(160)) }
                if !val.isEmpty && val != title { entry["value"] = String(val.prefix(160)) }
                if let frame = axFrame(el) {
                    entry["x"] = Int(frame.origin.x)
                    entry["y"] = Int(frame.origin.y)
                    entry["width"] = Int(frame.size.width)
                    entry["height"] = Int(frame.size.height)
                }
                results.append(entry)
            }

            if depth < maxDepth {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    // 只读枚举允许截断大表，写操作必须确认目标唯一。
                    for child in children.prefix(80) {
                        traverse(child, depth: depth + 1)
                        if results.count >= maxElements || visited >= maxVisited || Date() > deadline { break }
                    }
                }
            }
        }

        traverse(appEl, depth: 0)
        return results
    }

    // 一个控件的标题、描述、占位符可能重复；只按控件计数，精确命中优先。
    static func uniqueMatch(_ labels: [[String]], title: String?, allowPartial: Bool = true) -> Int? {
        guard let title else { return labels.count == 1 ? 0 : nil }
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let normalized = labels.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } }
        let exact = normalized.indices.filter { normalized[$0].contains(needle) }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        guard allowPartial else { return nil }
        let partial = normalized.indices.filter { normalized[$0].contains(where: { $0.contains(needle) }) }
        return partial.count == 1 ? partial.first : nil
    }

    static func axPress(pid: pid_t, appName: String, title: String, roleFilter: String?) -> Result<[String: Any], Error> {
        axWrite(pid: pid, appName: appName, title: title, roleFilter: roleFilter, value: nil)
    }

    static func axSetValue(pid: pid_t, appName: String, title: String?, roleFilter: String?, value: String) -> Result<[String: Any], Error> {
        axWrite(pid: pid, appName: appName, title: title, roleFilter: roleFilter, value: value)
    }

    private static func axWrite(pid: pid_t, appName: String, title: String?, roleFilter: String?, value: String?) -> Result<[String: Any], Error> {
        guard AXIsProcessTrusted() else { return .failure(failure(403, "Accessibility permission required.", "请为宿主应用开启“辅助功能”权限。")) }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        let needle = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wantedRole = roleFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle != "", wantedRole != "" else { return .failure(failure(400, "Empty AX title or role.", "指定的 AX title 或 role 不能为空。")) }
        let root = AXUIElementCreateApplication(pid)
        if isElectronOrChromiumApp(pid: pid) { ensureChromiumAccessibility(pid: pid, appEl: root) }
        var candidates: [(element: AXUIElement, role: String, labels: [String])] = []
        let deadline = DispatchTime.now() + 3.5
        var visited = 0

        func visit(_ element: AXUIElement, depth: Int) -> Bool {
            guard depth <= 24, visited < 3000, .now() < deadline, !ControlGate.isBlocked else { return false }
            visited += 1
            guard let role = axString(element, kAXRoleAttribute) else { return false }
            let matchesRole = wantedRole.map { role.lowercased() == $0 } ?? true
            let textRole = role == kAXTextFieldRole || role == kAXTextAreaRole
            if matchesRole && (value == nil || textRole) {
                var attrs = [kAXTitleAttribute, kAXDescriptionAttribute]
                if value != nil { attrs.append("AXPlaceholderValue") }
                let labels = attrs.compactMap { axString(element, $0) }.filter { !$0.isEmpty }
                if needle.map({ term in labels.contains { $0.lowercased().contains(term) } }) ?? true {
                    var settable: DarwinBoolean = false
                    let actionable = value == nil
                        ? axActionNames(element).contains(kAXPressAction)
                        : AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
                    if actionable && !candidates.contains(where: { CFEqual($0.element, element) }) {
                        candidates.append((element, role, labels))
                    }
                }
            }
            guard let children = axChildren(element) else { return false }
            for child in children where !visit(child, depth: depth + 1) { return false }
            return true
        }

        guard visit(root, depth: 0), .now() < deadline else {
            return .failure(ControlGate.isBlocked ? interrupted : failure(409, "Could not fully inspect the AX tree. No action performed.", "未能完整读取辅助功能树，未执行操作。"))
        }
        guard let index = uniqueMatch(candidates.map { $0.labels }, title: title) else {
            return .failure(failure(409, "No unique actionable AX element. Specify a more precise title or role.", "无法确定唯一可操作的控件。请提供更准确的 title 或 role。"))
        }
        let target = candidates[index]
        guard belongsToProcess(target.element, pid: pid) else { return .failure(failure(409, "AX target changed.", "目标控件已变化。")) }
        if let frame = axFrame(target.element) {
            VirtualCursorController.shared.animateClick(at: CGPoint(x: frame.midX, y: frame.midY), label: appName, pid: pid)
        }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        let err: AXError
        if let value {
            err = AXUIElementSetAttributeValue(target.element, kAXValueAttribute as CFString, value as CFTypeRef)
        } else {
            err = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        }
        guard err == .success else { return .failure(failure(Int(err.rawValue), "AX action failed with AXError \(err.rawValue).", "辅助功能操作失败，错误码 AXError \(err.rawValue)。")) }
        var result: [String: Any] = [
            "ok": true, "method": value == nil ? "AXUIElementPerformAction(AXPress)" : "AXUIElementSetAttributeValue(AXValue)",
            "app": appName, "pid": Int(pid), "role": target.role, "title": target.labels.first ?? "", "physical_cursor_moved": false
        ]
        if let value { result["length"] = value.count }
        return .success(result)
    }

    static func clickMenu(pid: pid_t, appName: String, path: String) -> Result<[String: Any], Error> {
        let components = path.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !components.contains("") else { return .failure(failure(400, "Empty menu path segment.", "菜单路径中的每一级都要有名称。")) }
        guard AXIsProcessTrusted() else { return .failure(failure(403, "Accessibility permission required.", "请为宿主应用开启“辅助功能”权限。")) }
        let app = AXUIElementCreateApplication(pid)
        guard var target = axElement(app, kAXMenuBarAttribute) else {
            return .failure(failure(404, "Could not access the menu bar.", "无法访问菜单栏。"))
        }
        for (index, name) in components.enumerated() {
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            guard let children = axChildren(target),
                  let match = uniqueMatch(children.map { [axString($0, kAXTitleAttribute) ?? ""] }, title: name, allowPartial: false) else {
                return .failure(failure(409, "No unique exact menu match for '\(name)'.", "无法唯一匹配菜单项“\(name)”。请检查名称是否完全一致。"))
            }
            target = children[match]
            if index < components.count - 1 {
                guard let submenus = axChildren(target)?.filter({ axString($0, kAXRoleAttribute) == kAXMenuRole }),
                      submenus.count == 1, let submenu = submenus.first else {
                    return .failure(failure(409, "No unique submenu for '\(name)'.", "无法确定“\(name)”对应的子菜单。"))
                }
                target = submenu
            }
        }
        guard belongsToProcess(target, pid: pid) else { return .failure(failure(409, "Menu target changed.", "目标菜单项已变化。")) }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        let err = AXUIElementPerformAction(target, kAXPressAction as CFString)
        guard err == .success else { return .failure(failure(Int(err.rawValue), "AX menu press failed with AXError \(err.rawValue).", "点击菜单项失败，错误码 AXError \(err.rawValue)。")) }
        return .success(["ok": true, "method": "AXMenuBar.AXPress", "app": appName, "path": path, "physical_cursor_moved": false])
    }

    // MARK: - 精确定位 AX 窗口与控件

    static func isElectronOrChromiumApp(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid),
              let bundle = app.bundleURL else { return false }
        let frameworks = bundle
            .appendingPathComponent("Contents")
            .appendingPathComponent("Frameworks")
        let fm = FileManager.default
        return fm.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path)
            || fm.fileExists(atPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path)
            || fm.fileExists(atPath: frameworks.appendingPathComponent("Google Chrome Framework.framework").path)
            || fm.fileExists(atPath: frameworks.appendingPathComponent("Chromium Framework.framework").path)
    }

    // 同名窗口不能靠标题区分。系统未导出映射函数时，要求非空标题与边界均唯一匹配。
    private typealias AXWindowIDFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32
    private static let axWindowID: AXWindowIDFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let symbol = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: AXWindowIDFn.self)
    }()

    private static func axWindowElement(appEl: AXUIElement, window: WindowInfo) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
              let windows = ref as? [AXUIElement] else { return nil }
        let matches = windows.filter { candidate in
            guard belongsToProcess(candidate, pid: window.pid) else { return false }
            if let getID = axWindowID {
                var id: CGWindowID = 0
                return getID(candidate, &id) == 0 && id != 0 && id == window.windowId
            }
            return !window.title.isEmpty && axString(candidate, kAXTitleAttribute) == window.title && axFrame(candidate) == window.bounds
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func moveWindow(_ window: WindowInfo, to requested: CGPoint) -> Result<[String: Any], Error> {
        guard let x = Int32(exactly: requested.x.rounded()), let y = Int32(exactly: requested.y.rounded()) else {
            return .failure(failure(400, "Invalid window position.", "窗口位置无效。"))
        }
        var point = CGPoint(x: Int(x), y: Int(y))
        func verified(_ method: String) -> [String: Any]? {
            for _ in 0..<8 {
                guard let current = WindowCapture.resolveWindow(windowId: Int(window.windowId), app: nil), current.pid == window.pid else { return nil }
                if abs(current.bounds.minX - point.x) < 1, abs(current.bounds.minY - point.y) < 1 {
                    return ["ok": true, "window_id": Int(window.windowId), "app": window.appName, "method": method,
                            "x": current.bounds.minX, "y": current.bounds.minY]
                }
                if ControlGate.isBlocked { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }
        guard ownsWindow(pid: window.pid, id: window.windowId), !ControlGate.isBlocked else { return .failure(interrupted) }
        // 私有接口有时返回 success 却不移窗。实际位置不符时，只对同一 AXWindow 再试一次绝对坐标。
        if SkyLightBridge.shared.moveWindow(windowId: window.windowId, to: point), let result = verified("SLSMoveWindow") {
            return .success(result)
        }
        let app = AXUIElementCreateApplication(window.pid)
        if AXIsProcessTrusted(), let target = axWindowElement(appEl: app, window: window),
           let value = AXValueCreate(.cgPoint, &point), !ControlGate.isBlocked,
           AXUIElementSetAttributeValue(target, kAXPositionAttribute as CFString, value) == .success,
           let result = verified("AXPosition") {
            return .success(result)
        }
        return .failure(failure(409, "Could not verify the requested position. Check list_windows before continuing.", "无法确认窗口是否移到了指定位置。请先调用 list_windows 核对。"))
    }

    // Chromium 首次开启无障碍树后需等应用生成节点。
    private static func ensureChromiumAccessibility(pid: pid_t, appEl: AXUIElement) {
        guard !ControlGate.isBlocked else { return }
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard !ControlGate.isBlocked else { return }
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        chromiumAXLock.lock()
        let firstEnable = chromiumAXEnabledPids.insert(pid).inserted
        if chromiumAXEnabledPids.count > 64 {
            chromiumAXEnabledPids = chromiumAXEnabledPids.filter { NSRunningApplication(processIdentifier: $0) != nil }
        }
        chromiumAXLock.unlock()

        if firstEnable {
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private static func axActionNames(_ el: AXUIElement) -> [String] {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(el, &namesRef) == .success, let arr = namesRef as? [String] else { return [] }
        return arr
    }

    private static func belongsToProcess(_ element: AXUIElement, pid: pid_t) -> Bool {
        var actual: pid_t = 0
        return pid > 0 && AXUIElementGetPid(element, &actual) == .success && actual == pid
    }

    private static func axElement(_ element: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    // 叶子节点没有 children 属正常情况；通信错误不能当成没有其他匹配项。
    private static func axChildren(_ element: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) {
        case .success: return ref as? [AXUIElement]
        case .attributeUnsupported, .noValue: return []
        default: return nil
        }
    }

    private static func axElementAtPoint(app: AXUIElement, target: AXUIElement, pid: pid_t, point: CGPoint, action: String) -> (AXUIElement, CGRect)? {
        let excluded: Set<String> = ["AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem", "AXApplication"]
        func actionable(_ element: AXUIElement) -> Bool {
            guard belongsToProcess(element, pid: pid), let owner = axElement(element, kAXWindowAttribute),
                  CFEqual(owner, target), let role = axString(element, kAXRoleAttribute), !excluded.contains(role) else { return false }
            return axActionNames(element).contains(action)
        }
        // 前台命中以系统返回的元素为准，向上只找本窗口内最近的可操作父级。
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success {
            for _ in 0..<10 {
                guard let current = hit, !ControlGate.isBlocked, !CFEqual(current, target),
                      let role = axString(current, kAXRoleAttribute), !excluded.contains(role) else { break }
                if let frame = axFrame(current), frame.contains(point), actionable(current) { return (current, frame) }
                hit = axElement(current, kAXParentAttribute)
            }
        }

        // 后台命中只搜索指定 AXWindow，不退回整棵进程树。候选不唯一、超时或遍历中断时不点击。
        let clipped: Set<String> = ["AXScrollArea", "AXToolbar", "AXSplitGroup"]
        var found: (AXUIElement, CGRect)?
        var visited = 0
        let deadline = DispatchTime.now() + 2.5
        func walk(_ element: AXUIElement, _ depth: Int) -> Bool {
            guard depth <= 24, visited < 6000, .now() < deadline, !ControlGate.isBlocked else { return false }
            visited += 1
            if depth > 0 {
                guard let role = axString(element, kAXRoleAttribute) else { return false }
                if excluded.contains(role) || role == kAXWindowRole { return true }
                if let frame = axFrame(element) {
                    if frame.contains(point) {
                        if actionable(element) {
                            if let existing = found, !CFEqual(existing.0, element) { return false }
                            found = (element, frame)
                        }
                    } else if clipped.contains(role) { return true }
                }
            }
            guard let children = axChildren(element) else { return false }
            for child in children where !walk(child, depth + 1) { return false }
            return true
        }
        guard walk(target, 0), .now() < deadline else { return nil }
        return found
    }

    private static func clickViaAX(window: WindowInfo, x: Double, y: Double, relative: Bool, isRight: Bool) -> Result<[String: Any], Error> {
        guard AXIsProcessTrusted() else { return .failure(failure(403, "Accessibility permission required.", "请为宿主应用开启“辅助功能”权限。")) }
        let app = AXUIElementCreateApplication(window.pid)
        if isElectronOrChromiumApp(pid: window.pid) { ensureChromiumAccessibility(pid: window.pid, appEl: app) }
        let action = isRight ? "AXShowMenu" : "AXPress"
        guard let target = axWindowElement(appEl: app, window: window), let bounds = axFrame(target),
              let point = checkedPoint(in: bounds, x: x, y: y, relative: relative) else {
            return .failure(failure(409, "No unique AX window containing this point.", "无法确定该坐标对应的唯一 AX 窗口。"))
        }
        guard let (el, frame) = axElementAtPoint(app: app, target: target, pid: window.pid, point: point, action: action) else {
            return .failure(ControlGate.isBlocked ? interrupted : failure(409, "No unique \(action) target. No physical click attempted.", "无法确定唯一的 \(action) 目标，未使用物理鼠标点击。"))
        }
        let role = axString(el, kAXRoleAttribute) ?? ""
        let title = axString(el, kAXTitleAttribute) ?? ""
        let desc = axString(el, kAXDescriptionAttribute) ?? ""
        guard ownsWindow(pid: window.pid, id: window.windowId), axFrame(target) == bounds,
              let owner = axElement(el, kAXWindowAttribute), CFEqual(owner, target), axFrame(el) == frame else {
            return .failure(failure(409, "AX target changed before click.", "点击前目标控件已变化。"))
        }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        let err = AXUIElementPerformAction(el, action as CFString)
        guard err == .success else { return .failure(failure(502, "AX action failed with AXError \(err.rawValue). No retry attempted.", "辅助功能操作失败，错误码 AXError \(err.rawValue)。未重试。")) }
        VirtualCursorController.shared.animateClick(at: point, label: window.appName, pid: window.pid)
        return .success([
            "ok": true, "method": "AXUIElementPerformAction(\(action))", "app": window.appName,
            "pid": Int(window.pid), "window_id": Int(window.windowId), "screen_x": Int(point.x), "screen_y": Int(point.y),
            "element_role": role, "element_title": title.isEmpty ? desc : title,
            "element_frame": [Int(frame.origin.x), Int(frame.origin.y), Int(frame.width), Int(frame.height)],
            "physical_cursor_moved": false, "focus_stolen": false, "ax_tree_enabled": true
        ])
    }

    // WindowServer 按前后顺序返回窗口。不能用 listWindows，它会过滤小窗口、菜单并按面积重排。
    static func isHIDTarget(_ window: WindowInfo, at point: CGPoint, frontPID: pid_t?, windows: [[String: Any]], overlayPID: pid_t) -> Bool {
        guard window.isOnScreen, frontPID == window.pid, window.bounds.contains(point) else { return false }
        var firstNormalWindow = true
        for entry in windows {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let dict = entry[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return false }
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha == 0 { continue }
            if pid == overlayPID && (layer == NSWindow.Level.floating.rawValue || layer == NSWindow.Level.screenSaver.rawValue) { continue }
            if layer == 0 && pid == window.pid {
                if firstNormalWindow && id != window.windowId { return false }
                firstNormalWindow = false
            }
            if frame.contains(point) {
                return pid == window.pid && id == window.windowId && layer == 0 && frame == window.bounds
            }
        }
        return false
    }

    private static func clickViaHID(window: WindowInfo, screenPoint: CGPoint, isRight: Bool, clicks: Int) -> Result<[String: Any], Error> {
        guard AXIsProcessTrusted() else { return .failure(failure(403, "HID requires Accessibility permission.", "使用 HID 前，请为宿主应用开启“辅助功能”权限。")) }
        func targetVisible() -> Bool {
            guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return false }
            return isHIDTarget(window, at: screenPoint, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                               windows: list, overlayPID: getpid())
        }
        let notVisible = failure(409, "HID requires the exact frontmost window with an unobstructed click point.", "使用 HID 时，目标窗口必须在最前方，且点击位置不能被遮挡。")
        guard targetVisible() else { return .failure(notVisible) }
        guard let saved = CGEvent(source: nil)?.location,
              let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left) else {
            return .failure(failure(500, "Cannot save cursor position or prepare HID event.", "无法保存光标位置或创建 HID 事件。"))
        }
        guard !ControlGate.isBlocked else { return .failure(interrupted) }
        move.post(tap: .cghidEventTap)
        var restored = false
        defer { if !restored { CGWarpMouseCursorPosition(saved) } }
        Thread.sleep(forTimeInterval: 0.03)
        for i in 1...clicks {
            guard let pair = mousePair(source: source, point: screenPoint, isRight: isRight, count: i) else {
                return .failure(failure(500, "Failed to create mouse event.", "无法创建鼠标事件。"))
            }
            // 悬停和前一次点击均可能弹出新菜单或使窗口消失。
            guard targetVisible() else { return .failure(notVisible) }
            guard !ControlGate.isBlocked else { return .failure(interrupted) }
            pair.down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.025)
            pair.up.post(tap: .cghidEventTap)
            if i < clicks { Thread.sleep(forTimeInterval: 0.04) }
        }
        Thread.sleep(forTimeInterval: 0.04)
        restored = CGWarpMouseCursorPosition(saved) == .success
        return .success([
            "ok": true, "method": "CGEventPost(.cghidEventTap)+cursor-restore", "app": window.appName,
            "pid": Int(window.pid), "window_id": Int(window.windowId), "screen_x": Int(screenPoint.x),
            "screen_y": Int(screenPoint.y), "physical_cursor_moved": true, "cursor_warped_then_restored": restored
        ])
    }

    // MARK: - 事件和无障碍属性

    // 字段 91、92 描述鼠标下的窗口；仅靠这两个值，后台 AppKit 实测收到的 windowNumber 为 0。
    // 还须同时写入事件所属窗口和窗口内落点。只有窗口号时，AppKit 会读到 (0, 0)。
    static func tagEvent(_ ev: CGEvent, window: WindowInfo) {
        guard let setWindowLocation, let field = CGEventField(rawValue: 51) else { return }
        let point = ev.location
        ev.setIntegerValueField(field, value: Int64(window.windowId))
        ev.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(window.pid))
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowId))
        ev.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowId))
        setWindowLocation(ev, CGPoint(x: point.x - window.bounds.minX, y: point.y - window.bounds.minY))
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz) else { return nil }
        let frame = CGRect(origin: pt, size: sz)
        return safeFrame(frame) ? frame : nil
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111
    ]
}
