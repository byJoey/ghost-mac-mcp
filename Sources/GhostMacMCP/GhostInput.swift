import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

enum GhostInput {
    // Undocumented but stable CGEventField IDs used by macOS WindowServer to route mouse events to a specific window
    private static let fieldWindowUnderMousePointer = CGEventField(rawValue: 91)!
    private static let fieldWindowUnderMousePointerThatCanHandle = CGEventField(rawValue: 92)!

    private static let chromiumAXLock = NSLock()
    private static var chromiumAXEnabledPids: Set<pid_t> = []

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
        let mode = delivery.lowercased()
        guard ["auto", "pid", "hid", "ax"].contains(mode) else {
            return .failure(NSError(domain: "GhostMac", code: 400, userInfo: [NSLocalizedDescriptionKey: "Unsupported delivery mode '\(delivery)'. Expected one of: auto, pid, hid, ax."]))
        }

        let chromium = isElectronOrChromiumApp(pid: window.pid)
        let screenPoint: CGPoint
        if relative {
            var origin = window.bounds.origin
            // With Stage Manager (or while the app is inactive) CGWindowList can report a strip tile
            // instead of the logical window frame. Prefer the AX frame for Electron/Chromium windows.
            if chromium, let frame = axWindowFrame(pid: window.pid, title: window.title) {
                origin = frame.origin
            }
            screenPoint = CGPoint(x: origin.x + x, y: origin.y + y)
        } else {
            screenPoint = CGPoint(x: x, y: y)
        }

        let isRight = (button.lowercased() == "right")
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = isRight ? .right : .left
        let clicks = max(1, min(clickCount, 3))

        if focus {
            if let app = NSRunningApplication(processIdentifier: window.pid) {
                app.activate()
                Thread.sleep(forTimeInterval: 0.12)
            }
        }

        // Chromium/Electron windows ignore CGEvent.postToPid clicks. Prefer an AX action on the
        // element under the point (enabling Chromium's accessibility tree first): that runs in the
        // background, never moves the pointer and never activates the app.
        if mode == "ax" {
            return clickViaAX(window: window, screenPoint: screenPoint, isRight: isRight, requestedClicks: clicks)
        }
        if mode == "auto" && chromium && clicks == 1 {
            if case .success(let res) = clickViaAX(window: window, screenPoint: screenPoint, isRight: isRight, requestedClicks: clicks) {
                return .success(res)
            }
        }

        let useHID = (mode == "hid") || (mode == "auto" && chromium)
        if useHID {
            if mode == "auto" && NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid {
                // A real HID click at this point would hit whatever window is actually on top
                // while the Electron window sits behind or in a Stage Manager strip.
                return .failure(NSError(domain: "GhostMac", code: 504, userInfo: [NSLocalizedDescriptionKey: "No AX action found at this point and the Electron/Chromium window is not frontmost; refusing a HID click that could hit another app."]))
            }
            VirtualCursorController.shared.animateClick(at: screenPoint, label: window.appName, pid: window.pid)
            return clickViaHID(window: window, screenPoint: screenPoint, isRight: isRight, clicks: clicks)
        }

        if !focus {
            // Trick target app into accepting background mouse events without raising it
            SkyLightBridge.shared.makeKeyWindowInBackground(pid: window.pid, windowId: window.windowId)
        }

        // Animate virtual cursor without moving physical mouse (only when target app is frontmost)
        VirtualCursorController.shared.animateClick(at: screenPoint, label: window.appName, pid: window.pid)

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

        VirtualCursorController.shared.animateMove(to: screenPoint, label: window.appName, pid: window.pid)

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
        if isElectronOrChromiumApp(pid: pid) {
            ensureChromiumAccessibility(pid: pid, appEl: appEl)
        }
        let titleNeedle = title.lowercased()
        let roleNeedle = roleFilter?.lowercased()
        var visited = 0
        let maxVisited = 3000
        let deadline = Date().addingTimeInterval(3.5)

        func findTarget(_ el: AXUIElement, depth: Int, exact: Bool) -> (AXUIElement, String, String, CGRect?)? {
            if depth > 20 || visited >= maxVisited || Date() > deadline { return nil }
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
            VirtualCursorController.shared.animateClick(at: CGPoint(x: f.midX, y: f.midY), label: appName, pid: pid)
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
        if isElectronOrChromiumApp(pid: pid) {
            ensureChromiumAccessibility(pid: pid, appEl: appEl)
        }
        let titleNeedle = title?.lowercased()
        let roleNeedle = (roleFilter?.isEmpty == false) ? roleFilter!.lowercased() : "axtext"
        var visited = 0
        let maxVisited = 3000
        let deadline = Date().addingTimeInterval(3.5)

        func findEditable(_ el: AXUIElement, depth: Int) -> (AXUIElement, String, String, CGRect?)? {
            if depth > 20 || visited >= maxVisited || Date() > deadline { return nil }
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
            VirtualCursorController.shared.animateClick(at: CGPoint(x: f.midX, y: f.midY), label: appName, pid: pid)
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

    // MARK: - Electron / Chromium AX & HID fallback

    /// Electron and CEF desktop windows ignore events posted with CGEvent.postToPid.
    static func isElectronOrChromiumApp(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid),
              let bundle = app.bundleURL else { return false }
        let frameworks = bundle
            .appendingPathComponent("Contents")
            .appendingPathComponent("Frameworks")
        let fm = FileManager.default
        return fm.fileExists(atPath: frameworks.appendingPathComponent("Electron Framework.framework").path)
            || fm.fileExists(atPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path)
    }

    /// Resolve the matching AXWindow element for a process and window title.
    private static func axWindowElement(appEl: AXUIElement, title: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement], !wins.isEmpty else { return nil }
        let target = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !target.isEmpty {
            if let exact = wins.first(where: { (axString($0, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == target }) {
                return exact
            }
            let lower = target.lowercased()
            if let partial = wins.first(where: { (axString($0, kAXTitleAttribute) ?? "").lowercased().contains(lower) }) {
                return partial
            }
        }
        return wins.count == 1 ? wins[0] : nil
    }

    /// Logical window frame from Accessibility (unaffected by Stage Manager's strip tile).
    private static func axWindowFrame(pid: pid_t, title: String) -> CGRect? {
        let appEl = AXUIElementCreateApplication(pid)
        ensureChromiumAccessibility(pid: pid, appEl: appEl)
        guard let winEl = axWindowElement(appEl: appEl, title: title) else { return nil }
        return axFrame(winEl)
    }

    /// Ask Chromium/Electron to expose its accessibility tree. Only sleeps on the first enable per PID.
    private static func ensureChromiumAccessibility(pid: pid_t, appEl: AXUIElement) {
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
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

    /// Fast positional hit-test via AXUIElementCopyElementAtPosition, walking up parents to find
    /// the nearest actionable element inside the target window. Returns nil when the hit lands on
    /// the menu bar or outside the target window (for example while tucked in a Stage Manager strip).
    private static func axElementAtPositionFast(
        appEl: AXUIElement,
        targetWindow: AXUIElement?,
        expectedPid: pid_t,
        point: CGPoint,
        wantedAction: String
    ) -> (AXUIElement, CGRect)? {
        if let win = targetWindow, let winFrame = axFrame(win), !winFrame.contains(point) {
            return nil
        }

        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appEl, Float(point.x), Float(point.y), &hitRef) == .success,
              var current = hitRef else {
            return nil
        }

        let excludedRoles: Set<String> = ["AXMenuBar", "AXMenuBarItem", "AXApplication"]
        for _ in 0..<10 {
            var hitPid: pid_t = 0
            if AXUIElementGetPid(current, &hitPid) == .success, hitPid != expectedPid {
                return nil
            }
            let role = axString(current, kAXRoleAttribute) ?? ""
            if excludedRoles.contains(role) {
                return nil
            }
            if let win = targetWindow {
                var hitWinRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(current, kAXWindowAttribute as CFString, &hitWinRef) == .success,
                   let hitWin = hitWinRef, CFGetTypeID(hitWin) == AXUIElementGetTypeID(),
                   !CFEqual(hitWin, win) {
                    return nil
                }
            }
            if axActionNames(current).contains(wantedAction),
               let f = axFrame(current), f.width > 1, f.height > 1, f.contains(point) {
                return (current, f)
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef, CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = parent as! AXUIElement
        }
        return nil
    }

    /// Find the most specific AX element whose frame contains `point` and that supports `wantedAction`.
    /// Tries fast positional hit-test first, then walks the target window's AX tree (which also works
    /// while the window is tucked in a Stage Manager strip).
    private static func axElementAtPoint(appEl: AXUIElement, window: WindowInfo, point: CGPoint, wantedAction: String) -> (AXUIElement, CGRect)? {
        let targetWindow = axWindowElement(appEl: appEl, title: window.title)
        if let fast = axElementAtPositionFast(appEl: appEl, targetWindow: targetWindow, expectedPid: window.pid, point: point, wantedAction: wantedAction) {
            return fast
        }

        let rootEl = targetWindow ?? appEl
        let clipRoles: Set<String> = ["AXScrollArea", "AXToolbar", "AXMenuBar", "AXSplitGroup"]

        var best: (AXUIElement, CGRect)?
        var visited = 0
        let deadline = Date().addingTimeInterval(2.5)
        func walk(_ el: AXUIElement, _ depth: Int) {
            if depth > 24 || visited > 6000 || Date() > deadline { return }
            visited += 1

            let frame = axFrame(el)
            if let f = frame, f.width > 1, f.height > 1 {
                if f.contains(point) {
                    if axActionNames(el).contains(wantedAction) {
                        if best == nil || (f.width * f.height) < (best!.1.width * best!.1.height) {
                            best = (el, f)
                        }
                    }
                } else if depth > 0, let role = axString(el, kAXRoleAttribute), clipRoles.contains(role) {
                    return
                }
            }

            var cRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cRef) == .success,
               let children = cRef as? [AXUIElement] {
                for child in children.prefix(200) {
                    walk(child, depth + 1)
                    if visited > 6000 || Date() > deadline { break }
                }
            }
        }
        walk(rootEl, 0)
        return best
    }

    /// Background click through Accessibility: find the most specific element at the point that
    /// supports AXPress/AXShowMenu and trigger it. Never moves the pointer and never activates the app.
    private static func clickViaAX(window: WindowInfo, screenPoint: CGPoint, isRight: Bool, requestedClicks: Int) -> Result<[String: Any], Error> {
        let appEl = AXUIElementCreateApplication(window.pid)
        ensureChromiumAccessibility(pid: window.pid, appEl: appEl)
        let wanted = isRight ? "AXShowMenu" : "AXPress"
        guard let (el, frame) = axElementAtPoint(appEl: appEl, window: window, point: screenPoint, wantedAction: wanted) else {
            return .failure(NSError(domain: "GhostMac", code: 503, userInfo: [NSLocalizedDescriptionKey: "No element with \(wanted) action at (\(Int(screenPoint.x)),\(Int(screenPoint.y)))"]))
        }

        VirtualCursorController.shared.animateClick(at: screenPoint, label: window.appName, pid: window.pid)

        let err = AXUIElementPerformAction(el, wanted as CFString)
        if err != .success {
            return .failure(NSError(domain: "GhostMac", code: 502, userInfo: [NSLocalizedDescriptionKey: "AX action failed with AXError \(err.rawValue)"]))
        }
        let role = axString(el, kAXRoleAttribute) ?? ""
        let title = axString(el, kAXTitleAttribute) ?? ""
        let desc = axString(el, kAXDescriptionAttribute) ?? ""
        var res: [String: Any] = [
            "ok": true,
            "method": "AXUIElementPerformAction(\(wanted))",
            "app": window.appName,
            "pid": Int(window.pid),
            "window_id": Int(window.windowId),
            "screen_x": Int(screenPoint.x),
            "screen_y": Int(screenPoint.y),
            "element_role": role,
            "element_title": title.isEmpty ? desc : title,
            "element_frame": [Int(frame.origin.x), Int(frame.origin.y), Int(frame.width), Int(frame.height)],
            "physical_cursor_moved": false,
            "focus_stolen": false,
            "ax_tree_enabled": true
        ]
        if requestedClicks > 1 {
            res["clicks_performed"] = 1
        }
        return .success(res)
    }

    /// System-level HID click for windows that ignore postToPid (needs Accessibility trust).
    /// The physical pointer moves for the duration of the click and is warped back afterwards.
    private static func clickViaHID(window: WindowInfo, screenPoint: CGPoint, isRight: Bool, clicks: Int) -> Result<[String: Any], Error> {
        guard AXIsProcessTrusted() else {
            return .failure(NSError(domain: "GhostMac", code: 501, userInfo: [NSLocalizedDescriptionKey: "HID fallback requires Accessibility permission for the host app (Terminal or MCP client)."]))
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGEventSource"]))
        }
        let saved = CGEvent(source: nil)?.location ?? screenPoint
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = isRight ? .right : .left

        // Move first so hover-sensitive views update their hit-test target.
        if let moveEv = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: screenPoint, mouseButton: .left) {
            moveEv.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.03)
        }
        for i in 1...clicks {
            guard let downEv = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: screenPoint, mouseButton: cgButton),
                  let upEv = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: screenPoint, mouseButton: cgButton) else {
                return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to create mouse CGEvent"]))
            }
            downEv.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            upEv.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            downEv.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.025)
            upEv.post(tap: .cghidEventTap)
            if i < clicks { Thread.sleep(forTimeInterval: 0.04) }
        }
        Thread.sleep(forTimeInterval: 0.04)
        CGWarpMouseCursorPosition(saved)

        return .success([
            "ok": true,
            "method": "CGEventPost(.cghidEventTap)+cursor-restore",
            "app": window.appName,
            "pid": Int(window.pid),
            "window_id": Int(window.windowId),
            "screen_x": Int(screenPoint.x),
            "screen_y": Int(screenPoint.y),
            "physical_cursor_moved": true,
            "cursor_warped_then_restored": true,
            "note": "Electron/Chromium fallback: system HID click; physical pointer moved briefly and restored."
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
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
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
