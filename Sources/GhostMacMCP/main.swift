import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: MCPServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.setup()
        ChromeBridge.shared.start(port: 18765)
        let mcp = MCPServer(toolExecutor: handleToolCall)
        server = mcp
        mcp.start()
    }

    private func handleToolCall(name: String, args: [String: Any]) -> MCPToolResult {
        switch name {
        case "check_permissions":
            let ax = AXIsProcessTrusted()
            let screen = CGPreflightScreenCaptureAccess()
            return .json([
                "accessibility": ax,
                "screen_recording": screen,
                "paused_by_user": StatusBarController.shared.isPaused,
                "virtual_cursor_enabled": StatusBarController.shared.showVirtualCursor,
                "skylight_background_focus": SkyLightBridge.shared.isAvailable,
                "virtual_display": VirtualDisplayManager.shared.info,
                "chrome_extension_connected": ChromeBridge.shared.isConnected,
                "chrome_bridge_port": Int(ChromeBridge.shared.port)
            ])

        case "list_windows":
            let app = args["app"] as? String
            let windows = WindowCapture.listWindows(appFilter: app)
            return .json([
                "count": windows.count,
                "windows": windows.map { $0.toDict() }
            ])

        case "screenshot_window":
            let wid = args["window_id"] as? Int
            let app = args["app"] as? String
            let title = args["title"] as? String
            let maxDim = args["max_dimension"] as? Int ?? 1440

            guard let win = WindowCapture.resolveWindow(windowId: wid, app: app, title: title) else {
                return .text("Window not found (app=\(app ?? "nil"), window_id=\(wid.map(String.init) ?? "nil")).", isError: true)
            }

            StatusBarController.shared.beginActivity(app: win.appName, action: "screenshot_window")
            WindowBadgeController.shared.showBadge(for: win)
            defer { StatusBarController.shared.endActivity() }

            switch WindowCapture.captureWindow(window: win, maxDimension: maxDim) {
            case .success(let img):
                let scaleX = Double(win.bounds.width) / Double(max(1, img.imgWidth))
                let scaleY = Double(win.bounds.height) / Double(max(1, img.imgHeight))
                let caption = """
                Captured window_id=\(win.windowId) (\(win.appName) - \(win.title)) in background without focusing.
                Image: \(img.imgWidth)x\(img.imgHeight) px | Window logical bounds: x=\(Int(win.bounds.origin.x)), y=\(Int(win.bounds.origin.y)), w=\(Int(win.bounds.width)), h=\(Int(win.bounds.height))
                Relative click mapping: rel_x = image_x * \(String(format: "%.4f", scaleX)), rel_y = image_y * \(String(format: "%.4f", scaleY))
                """
                return .image(base64: img.base64, mimeType: "image/jpeg", caption: caption)
            case .failure(let err):
                return .text("Failed to capture window: \(err.localizedDescription)", isError: true)
            }

        case "click_window":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            let wid = args["window_id"] as? Int
            let app = args["app"] as? String
            guard let x = doubleArg(args["x"]), let y = doubleArg(args["y"]) else {
                return .text("Missing numeric x/y coordinates.", isError: true)
            }
            let relative = args["relative"] as? Bool ?? true
            let button = args["button"] as? String ?? "left"
            let clickCount = args["click_count"] as? Int ?? 1
            let focus = args["focus"] as? Bool ?? false
            let delivery = args["delivery"] as? String ?? "auto"

            guard let win = WindowCapture.resolveWindow(windowId: wid, app: app) else {
                return .text("Target window not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: win.appName, action: "click_window")
            WindowBadgeController.shared.showBadge(for: win)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.clickWindow(window: win, x: x, y: y, relative: relative, button: button, clickCount: clickCount, focus: focus, delivery: delivery) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "scroll_window":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            let wid = args["window_id"] as? Int
            let app = args["app"] as? String
            guard let dy = intArg(args["delta_y"]) else {
                return .text("Missing integer delta_y.", isError: true)
            }
            let dx = intArg(args["delta_x"]) ?? 0
            let x = doubleArg(args["x"])
            let y = doubleArg(args["y"])
            let relative = args["relative"] as? Bool ?? true

            guard let win = WindowCapture.resolveWindow(windowId: wid, app: app) else {
                return .text("Target window not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: win.appName, action: "scroll_window")
            WindowBadgeController.shared.showBadge(for: win)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.scrollWindow(window: win, x: x, y: y, relative: relative, deltaY: Int32(dy), deltaX: Int32(dx)) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "type_text":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let text = args["text"] as? String else {
                return .text("Missing text.", isError: true)
            }
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: target.appName, action: "type_text")
            WindowBadgeController.shared.showBadge(forApp: target.appName)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.typeText(pid: target.pid, appName: target.appName, text: text) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "press_key":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let key = args["key"] as? String else {
                return .text("Missing key.", isError: true)
            }
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: target.appName, action: "press_key")
            WindowBadgeController.shared.showBadge(forApp: target.appName)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.pressKey(pid: target.pid, appName: target.appName, combo: key) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "get_ui_elements":
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }
            let role = args["role"] as? String
            let title = args["title"] as? String
            let defaultDepth = GhostInput.isElectronOrChromiumApp(pid: target.pid) ? 16 : 6
            let maxDepth = min(24, max(1, intArg(args["max_depth"]) ?? defaultDepth))
            let maxElements = min(200, max(1, intArg(args["max_elements"]) ?? 80))

            StatusBarController.shared.beginActivity(app: target.appName, action: "get_ui_elements")
            defer { StatusBarController.shared.endActivity() }

            let elements = GhostInput.getUIElements(pid: target.pid, roleFilter: role, titleFilter: title, maxDepth: maxDepth, maxElements: maxElements)
            return .json([
                "app": target.appName,
                "pid": Int(target.pid),
                "count": elements.count,
                "elements": elements
            ])

        case "ax_press":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let title = args["title"] as? String else {
                return .text("Missing title.", isError: true)
            }
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: target.appName, action: "ax_press")
            WindowBadgeController.shared.showBadge(forApp: target.appName)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.axPress(pid: target.pid, appName: target.appName, title: title, roleFilter: args["role"] as? String) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "click_menu":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let path = args["path"] as? String else {
                return .text("Missing path.", isError: true)
            }
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: target.appName, action: "click_menu")
            WindowBadgeController.shared.showBadge(forApp: target.appName)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.clickMenu(pid: target.pid, appName: target.appName, path: path) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "ax_set_value":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let value = args["value"] as? String else {
                return .text("Missing value.", isError: true)
            }
            guard let target = WindowCapture.resolvePid(pid: intArg(args["pid"]), app: args["app"] as? String) else {
                return .text("Target application not found.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: target.appName, action: "ax_set_value")
            WindowBadgeController.shared.showBadge(forApp: target.appName)
            defer { StatusBarController.shared.endActivity() }

            switch GhostInput.axSetValue(pid: target.pid, appName: target.appName, title: args["title"] as? String, roleFilter: args["role"] as? String, value: value) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "virtual_display_create":
            let w = intArg(args["width"]) ?? 1440
            let h = intArg(args["height"]) ?? 900
            let hidpi = args["hidpi"] as? Bool ?? false
            switch VirtualDisplayManager.shared.create(width: w, height: h, hiDPI: hidpi) {
            case .success(let info): return .json(info)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "virtual_display_destroy":
            return .json(VirtualDisplayManager.shared.destroy())

        case "move_window":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let win = WindowCapture.resolveWindow(windowId: intArg(args["window_id"]), app: args["app"] as? String) else {
                return .text("Target window not found.", isError: true)
            }
            let targetPt: CGPoint
            if args["to_virtual_display"] as? Bool == true {
                let info = VirtualDisplayManager.shared.info
                guard info["active"] as? Bool == true,
                      let bx = info["bounds_x"] as? Int,
                      let by = info["bounds_y"] as? Int else {
                    return .text("Virtual display is not active. Call virtual_display_create first.", isError: true)
                }
                targetPt = CGPoint(x: bx + 40, y: by + 40)
            } else if let x = doubleArg(args["x"]), let y = doubleArg(args["y"]) {
                targetPt = CGPoint(x: x, y: y)
            } else {
                return .text("Specify either x/y or to_virtual_display=true.", isError: true)
            }

            StatusBarController.shared.beginActivity(app: win.appName, action: "move_window")
            defer { StatusBarController.shared.endActivity() }

            let ok = SkyLightBridge.shared.moveWindow(windowId: win.windowId, to: targetPt)
            return .json([
                "ok": ok,
                "window_id": Int(win.windowId),
                "app": win.appName,
                "x": Int(targetPt.x),
                "y": Int(targetPt.y)
            ])

        case "chrome_list_tabs":
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_list_tabs")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "list_tabs") {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_open_tab":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let url = args["url"] as? String else { return .text("Missing url.", isError: true) }
            let active = args["active"] as? Bool ?? false
            let grouped = args["grouped"] as? Bool ?? true
            var params: [String: Any] = ["url": url, "active": active, "grouped": grouped]
            if let groupName = args["group_name"] as? String { params["group_name"] = groupName }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_open_tab")
            WindowBadgeController.shared.showBadge(forApp: "Google Chrome")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "open_tab", params: params) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_close_tab":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let tabId = intArg(args["tab_id"]) else { return .text("Missing tab_id.", isError: true) }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_close_tab")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "close_tab", params: ["tab_id": tabId]) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_read_page":
            var params: [String: Any] = ["max_chars": intArg(args["max_chars"]) ?? 4000]
            if let tid = intArg(args["tab_id"]) { params["tab_id"] = tid }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_read_page")
            WindowBadgeController.shared.showBadge(forApp: "Google Chrome")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "read_page", params: params) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_click":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            var params: [String: Any] = [:]
            if let tid = intArg(args["tab_id"]) { params["tab_id"] = tid }
            if let sel = args["selector"] as? String { params["selector"] = sel }
            if let txt = args["text"] as? String { params["text"] = txt }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_click")
            WindowBadgeController.shared.showBadge(forApp: "Google Chrome")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "click", params: params) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_fill":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let sel = args["selector"] as? String, let val = args["value"] as? String else {
                return .text("Missing selector or value.", isError: true)
            }
            var params: [String: Any] = ["selector": sel, "value": val]
            if let tid = intArg(args["tab_id"]) { params["tab_id"] = tid }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_fill")
            WindowBadgeController.shared.showBadge(forApp: "Google Chrome")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "fill", params: params) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        case "chrome_eval":
            if StatusBarController.shared.isPaused {
                return .text("Action blocked: GhostMac is paused by the user in the menu bar.", isError: true)
            }
            guard let expr = args["expression"] as? String else { return .text("Missing expression.", isError: true) }
            var params: [String: Any] = ["expression": expr]
            if let tid = intArg(args["tab_id"]) { params["tab_id"] = tid }
            StatusBarController.shared.beginActivity(app: "Chrome", action: "chrome_eval")
            WindowBadgeController.shared.showBadge(forApp: "Google Chrome")
            defer { StatusBarController.shared.endActivity() }
            switch ChromeBridge.shared.call(action: "eval", params: params) {
            case .success(let res): return .json(res)
            case .failure(let err): return .text(err.localizedDescription, isError: true)
            }

        default:
            return .text("Unknown tool: \(name)", isError: true)
        }
    }

    private func doubleArg(_ val: Any?) -> Double? {
        if let d = val as? Double { return d }
        if let i = val as? Int { return Double(i) }
        if let n = val as? NSNumber { return n.doubleValue }
        return nil
    }

    private func intArg(_ val: Any?) -> Int? {
        if let i = val as? Int { return i }
        if let d = val as? Double { return Int(d) }
        if let n = val as? NSNumber { return n.intValue }
        return nil
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
