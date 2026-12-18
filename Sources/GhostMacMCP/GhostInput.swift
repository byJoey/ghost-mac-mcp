import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

enum GhostInput {
    // Undocumented but stable CGEventField IDs used by macOS WindowServer to route mouse events to a specific window
    private static let fieldWindowUnderMousePointer = CGEventField(rawValue: 91)!
    private static let fieldWindowUnderMousePointerThatCanHandle = CGEventField(rawValue: 92)!

    static func clickWindow(
        window: WindowInfo,
        x: Double,
        y: Double,
        relative: Bool,
        button: String,
        clickCount: Int,
        focus: Bool
    ) -> Result<[String: Any], Error> {
        let screenPoint: CGPoint
        if relative {
            screenPoint = CGPoint(x: window.bounds.origin.x + x, y: window.bounds.origin.y + y)
        } else {
            screenPoint = CGPoint(x: x, y: y)
        }

        if focus {
            if let app = NSRunningApplication(processIdentifier: window.pid) {
                app.activate()
                Thread.sleep(forTimeInterval: 0.12)
            }
        } else {
            // Trick target app into accepting background mouse events without raising it
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: window.pid, windowId: window.windowId)
        }

        // Animate virtual cursor without moving physical mouse
        VirtualCursorController.shared.animateClick(at: screenPoint, label: window.appName)

        let isRight = (button.lowercased() == "right")
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = isRight ? .right : .left
        let clicks = max(1, min(clickCount, 3))

        guard let source = CGEventSource(stateID: .privateState) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGEventSource"]))
        }

        // Post mouseMoved first so hover-sensitive views update their hit-test target
        if let moveEv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left) {
            tagEvent(moveEv, windowId: window.windowId, pid: window.pid)
            moveEv.postToPid(window.pid)
        }

        for i in 1...clicks {
            guard let downEv = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: screenPoint, mouseButton: cgButton),
                  let upEv = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: screenPoint, mouseButton: cgButton) else {
                return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create mouse CGEvent"]))
            }
            downEv.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            upEv.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            tagEvent(downEv, windowId: window.windowId, pid: window.pid)
            tagEvent(upEv, windowId: window.windowId, pid: window.pid)

            downEv.postToPid(window.pid)
            Thread.sleep(forTimeInterval: 0.025)
            upEv.postToPid(window.pid)
            if i < clicks {
                Thread.sleep(forTimeInterval: 0.04)
            }
        }

        return .success([
            "ok": true,
            "method": "CGEventPostToPid",
            "app": window.appName,
            "pid": Int(window.pid),
            "window_id": Int(window.windowId),
            "screen_x": Int(screenPoint.x),
            "screen_y": Int(screenPoint.y),
            "physical_cursor_moved": false
        ])
    }

    static func scrollWindow(
        window: WindowInfo,
        x: Double?,
        y: Double?,
        relative: Bool,
        deltaY: Int32,
        deltaX: Int32
    ) -> Result<[String: Any], Error> {
        let screenPoint: CGPoint
        if let x = x, let y = y {
            screenPoint = relative
                ? CGPoint(x: window.bounds.origin.x + x, y: window.bounds.origin.y + y)
                : CGPoint(x: x, y: y)
        } else {
            screenPoint = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        }

        VirtualCursorController.shared.animateMove(to: screenPoint, label: window.appName)

        guard let source = CGEventSource(stateID: .privateState),
              let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create scroll CGEvent"]))
        }
        ev.location = screenPoint
        tagEvent(ev, windowId: window.windowId, pid: window.pid)
        ev.postToPid(window.pid)

        return .success([
            "ok": true,
            "method": "CGEventPostToPid",
            "app": window.appName,
            "window_id": Int(window.windowId),
            "delta_y": Int(deltaY),
            "delta_x": Int(deltaX),
            "physical_cursor_moved": false
        ])
    }

    static func typeText(pid: pid_t, appName: String, text: String, windowId: CGWindowID? = nil) -> Result<[String: Any], Error> {
        if let wid = windowId {
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: pid, windowId: wid)
        } else if let win = WindowCapture.resolveWindow(windowId: nil, app: appName) {
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: pid, windowId: win.windowId)
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGEventSource"]))
        }
        let utf16 = Array(text.utf16)
        // Send in small chunks so apps handle Unicode reliably
        let chunkSize = 16
        var idx = 0
        while idx < utf16.count {
            let end = min(idx + chunkSize, utf16.count)
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.postToPid(pid)
                Thread.sleep(forTimeInterval: 0.01)
                up.postToPid(pid)
                Thread.sleep(forTimeInterval: 0.01)
            }
            idx = end
        }
        return .success([
            "ok": true,
            "method": "CGEventPostToPid",
            "app": appName,
            "pid": Int(pid),
            "length": text.count
        ])
    }

    static func pressKey(pid: pid_t, appName: String, combo: String, windowId: CGWindowID? = nil) -> Result<[String: Any], Error> {
        if let wid = windowId {
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: pid, windowId: wid)
        } else if let win = WindowCapture.resolveWindow(windowId: nil, app: appName) {
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: pid, windowId: win.windowId)
        }
        let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let keyName = parts.last else {
            return .failure(NSError(domain: "GhostMac", code: 400, userInfo: [NSLocalizedDescriptionKey: "Empty key combo"]))
        }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "alt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }
        guard let keyCode = keyCodeMap[keyName] else {
            return .failure(NSError(domain: "GhostMac", code: 400, userInfo: [NSLocalizedDescriptionKey: "Unsupported key name: \(keyName)"]))
        }
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create keyboard CGEvent"]))
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        Thread.sleep(forTimeInterval: 0.02)
        up.postToPid(pid)

        return .success([
            "ok": true,
            "method": "CGEventPostToPid",
            "app": appName,
            "pid": Int(pid),
            "key": combo
        ])
    }

    // MARK: - Accessibility (AXUIElement) - Zero cursor movement, zero focus steal

    static func getUIElements(
        pid: pid_t,
        roleFilter: String?,
        titleFilter: String?,
        maxDepth: Int,
        maxElements: Int
    ) -> [[String: Any]] {
        let appEl = AXUIElementCreateApplication(pid)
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
            let val = axString(el, kAXValueAttribute) ?? ""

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
                    // Cap huge tables/lists so we don't stall on 6000-row mailboxes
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

    static func axPress(pid: pid_t, appName: String, title: String, roleFilter: String?) -> Result<[String: Any], Error> {
        let appEl = AXUIElementCreateApplication(pid)
        let titleNeedle = title.lowercased()
        let roleNeedle = roleFilter?.lowercased()
        var visited = 0
        let maxVisited = 3000
        let deadline = Date().addingTimeInterval(3.5)

        func findTarget(_ el: AXUIElement, depth: Int, exact: Bool) -> (AXUIElement, String, String, CGRect?)? {
            if depth > 9 || visited >= maxVisited || Date() > deadline { return nil }
            visited += 1

            let role = axString(el, kAXRoleAttribute) ?? ""
            let t = axString(el, kAXTitleAttribute) ?? ""
            let d = axString(el, kAXDescriptionAttribute) ?? ""

            let titleMatch: Bool
            if exact {
                titleMatch = t.lowercased() == titleNeedle || d.lowercased() == titleNeedle
            } else {
                titleMatch = t.lowercased().contains(titleNeedle) || d.lowercased().contains(titleNeedle)
            }
            let roleMatch = (roleNeedle == nil || roleNeedle!.isEmpty) || role.lowercased().contains(roleNeedle!)

            if titleMatch && roleMatch {
                return (el, role, t.isEmpty ? d : t, axFrame(el))
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(80) {
                    if let found = findTarget(child, depth: depth + 1, exact: exact) {
                        return found
                    }
                }
            }
            return nil
        }

        // Exact match first so "清除" won't accidentally hit "清除记忆"
        let resolved = findTarget(appEl, depth: 0, exact: true) ?? {
            visited = 0
            return findTarget(appEl, depth: 0, exact: false)
        }()

        guard let (target, role, matchedTitle, frame) = resolved else {
            return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "No AX element matching '\(title)' found in \(appName)"]))
        }

        if let f = frame, f.width > 0, f.height > 0 {
            VirtualCursorController.shared.animateClick(at: CGPoint(x: f.midX, y: f.midY), label: appName)
        }

        let err = AXUIElementPerformAction(target, kAXPressAction as CFString)
        if err != .success {
            return .failure(NSError(domain: "GhostMac", code: Int(err.rawValue), userInfo: [NSLocalizedDescriptionKey: "AXPress failed with AXError \(err.rawValue)"]))
        }

        return .success([
            "ok": true,
            "method": "AXUIElementPerformAction(AXPress)",
            "app": appName,
            "role": role,
            "title": matchedTitle,
            "physical_cursor_moved": false
        ])
    }

    static func axSetValue(pid: pid_t, appName: String, title: String?, roleFilter: String?, value: String) -> Result<[String: Any], Error> {
        let appEl = AXUIElementCreateApplication(pid)
        let titleNeedle = title?.lowercased()
        let roleNeedle = (roleFilter?.isEmpty == false) ? roleFilter!.lowercased() : "axtext"
        var visited = 0
        let maxVisited = 3000
        let deadline = Date().addingTimeInterval(3.5)

        func findEditable(_ el: AXUIElement, depth: Int) -> (AXUIElement, String, String, CGRect?)? {
            if depth > 10 || visited >= maxVisited || Date() > deadline { return nil }
            visited += 1

            let role = axString(el, kAXRoleAttribute) ?? ""
            let t = axString(el, kAXTitleAttribute) ?? ""
            let d = axString(el, kAXDescriptionAttribute) ?? ""
            let ph = axString(el, "AXPlaceholderValue") ?? ""

            let roleMatch = role.lowercased().contains(roleNeedle)
            let titleMatch: Bool
            if let tn = titleNeedle, !tn.isEmpty {
                titleMatch = t.lowercased().contains(tn) || d.lowercased().contains(tn) || ph.lowercased().contains(tn)
            } else {
                titleMatch = true
            }

            if roleMatch && titleMatch {
                var settable: DarwinBoolean = false
                if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
                    return (el, role, t.isEmpty ? (d.isEmpty ? ph : d) : t, axFrame(el))
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(80) {
                    if let found = findEditable(child, depth: depth + 1) {
                        return found
                    }
                }
            }
            return nil
        }

        guard let (target, role, matchedTitle, frame) = findEditable(appEl, depth: 0) else {
            return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "No settable AX text element found in \(appName)"]))
        }

        if let f = frame, f.width > 0, f.height > 0 {
            VirtualCursorController.shared.animateClick(at: CGPoint(x: f.midX, y: f.midY), label: appName)
        }

        let err = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, value as CFTypeRef)
        if err != .success {
            return .failure(NSError(domain: "GhostMac", code: Int(err.rawValue), userInfo: [NSLocalizedDescriptionKey: "AXSetValue failed with AXError \(err.rawValue)"]))
        }

        return .success([
            "ok": true,
            "method": "AXUIElementSetAttributeValue(AXValue)",
            "app": appName,
            "role": role,
            "title": matchedTitle,
            "length": value.count,
            "physical_cursor_moved": false
        ])
    }

    static func clickMenu(pid: pid_t, appName: String, path: String) -> Result<[String: Any], Error> {
        let components = path.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !components.isEmpty else {
            return .failure(NSError(domain: "GhostMac", code: 400, userInfo: [NSLocalizedDescriptionKey: "Empty menu path"]))
        }

        let appEl = AXUIElementCreateApplication(pid)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = menuBarRef else {
            return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "Could not access menu bar of \(appName)"]))
        }

        var currentContainer = menuBar as! AXUIElement
        var targetItem: AXUIElement?

        for (index, name) in components.enumerated() {
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentContainer, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement] else {
                return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "Menu level '\(name)' has no children"]))
            }

            guard let matched = children.first(where: { (axString($0, kAXTitleAttribute) ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame })
                    ?? children.first(where: { (axString($0, kAXTitleAttribute) ?? "").lowercased().contains(name.lowercased()) }) else {
                let available = children.compactMap { axString($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
                return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "Menu item '\(name)' not found. Available: \(available.prefix(15).joined(separator: ", "))"]))
            }

            if index == components.count - 1 {
                targetItem = matched
            } else {
                // Drill into submenu (AXMenu child of AXMenuBarItem / AXMenuItem)
                var subChildrenRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(matched, kAXChildrenAttribute as CFString, &subChildrenRef) == .success,
                      let subChildren = subChildrenRef as? [AXUIElement],
                      let submenu = subChildren.first else {
                    return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "Menu '\(name)' has no submenu"]))
                }
                currentContainer = submenu
            }
        }

        guard let item = targetItem else {
            return .failure(NSError(domain: "GhostMac", code: 404, userInfo: [NSLocalizedDescriptionKey: "Target menu item not resolved"]))
        }

        let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
        if err != .success {
            return .failure(NSError(domain: "GhostMac", code: Int(err.rawValue), userInfo: [NSLocalizedDescriptionKey: "AXPress on menu item failed with AXError \(err.rawValue)"]))
        }

        return .success([
            "ok": true,
            "method": "AXMenuBar.AXPress",
            "app": appName,
            "path": path,
            "physical_cursor_moved": false
        ])
    }

    // MARK: - Helpers

    private static func tagEvent(_ ev: CGEvent, windowId: CGWindowID, pid: pid_t) {
        ev.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        ev.setIntegerValueField(fieldWindowUnderMousePointer, value: Int64(windowId))
        ev.setIntegerValueField(fieldWindowUnderMousePointerThatCanHandle, value: Int64(windowId))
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
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(posVal as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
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
