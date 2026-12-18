import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

extension MCPToolResult {
    static func failure(_ message: String) -> Self { .text(message, isError: true) }

    static func from(_ result: Result<[String: Any], Error>) -> Self {
        switch result {
        case .success(let data): return .json(data)
        case .failure(let error): return .failure(error.localizedDescription)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: MCPServer?
    private let computer = ComputerActions()
    private var chromeTask = ChromeTask()
    private let reads: Set<String> = ["check_permissions", "list_windows", "screenshot_window", "get_ui_elements", "chrome_list_tabs", "chrome_read_page"]

    func applicationDidFinishLaunching(_ notification: Notification) {
        StatusBarController.shared.setup()
        let mcp = MCPServer(toolExecutor: handleToolCall)
        server = mcp
        mcp.start()
    }

    private func handleToolCall(name: String, args: [String: Any]) -> MCPToolResult {
        if !reads.contains(name) && ControlGate.isBlocked {
            return .failure(L10n.text("Control paused or request cancelled. Issue a new request after resuming.", "操控已暂停或请求已取消。恢复后请重新发起操作。"))
        }
        if !reads.contains(name) && name != "computer_actions" { computer.invalidate() }
        let targetApp = args["app"] as? String
        let wid = args["window_id"] as? Int
        let title = args["title"] as? String
        let role = args["role"] as? String
        let x = args["x"] as? Double, y = args["y"] as? Double
        let relative = args["relative"] as? Bool ?? true
        switch name {
        case "check_permissions":
            return .json([
                "accessibility": AXIsProcessTrusted(), "screen_recording": CGPreflightScreenCaptureAccess(),
                "post_events": CGPreflightPostEventAccess(), "window_pointer_routing": GhostInput.canRoutePointer, "paused_by_user": ControlGate.snapshot().paused,
                "virtual_cursor_enabled": StatusBarController.shared.showVirtualCursor,
                "skylight_background_focus": SkyLightBridge.shared.isAvailable,
                "virtual_display": VirtualDisplayManager.shared.info,
                "chrome_extension_connected": ChromeBridge.isConnected,
                "chrome_bridge": "native_messaging",
                "chrome_eval_enabled": ProcessInfo.processInfo.environment["GHOSTMAC_ALLOW_EVAL"] == "1"
            ])
        case "list_windows":
            let windows = WindowCapture.listWindows(appFilter: targetApp)
            return .json(["count": windows.count, "windows": windows.map { $0.toDict() }])
        case "computer_actions":
            return computer.perform(args)
        case "screenshot_window", "click_window", "scroll_window", "move_window":
            guard let win = WindowCapture.resolveWindow(windowId: wid, app: targetApp, title: title) else {
                return .failure(L10n.text("No unique window matches all supplied fields. Use list_windows and specify window_id.", "无法唯一确定窗口。请用 list_windows 查找窗口，再指定 window_id。"))
            }
            StatusBarController.shared.beginActivity(app: win.appName, action: name)
            defer { StatusBarController.shared.endActivity() }
            if name != "move_window" { WindowBadgeController.shared.showBadge(for: win, action: name) }
            if name == "screenshot_window" {
                return computer.screenshot(win, maxDimension: args["max_dimension"] as? Int ?? 1440)
            }
            if name == "scroll_window" {
                guard let dy = args["delta_y"] as? Int32, let dx = (args["delta_x"] ?? NSNumber(value: 0)) as? Int32 else {
                    return .failure(L10n.text("Expected 32-bit scroll deltas.", "滚动距离需要用 32 位整数表示。"))
                }
                return .from(GhostInput.scrollWindow(window: win, x: x, y: y, relative: relative, deltaY: dy, deltaX: dx))
            }
            if name == "move_window" {
                if args["to_virtual_display"] as? Bool == true {
                    return .from(VirtualDisplayManager.shared.moveHere(win))
                }
                guard let x, let y else { return .failure(L10n.text("Provide x/y or to_virtual_display=true.", "请提供 x、y 坐标，或设置 to_virtual_display=true。")) }
                return .from(GhostInput.moveWindow(win, to: CGPoint(x: x, y: y)))
            }
            guard let x, let y else { return .failure(L10n.text("Missing click point.", "请提供点击坐标。")) }
            return .from(GhostInput.clickWindow(window: win, x: x, y: y, relative: relative,
                                                button: args["button"] as? String ?? "left", clickCount: args["click_count"] as? Int ?? 1,
                                                focus: args["focus"] as? Bool ?? false, delivery: args["delivery"] as? String ?? "auto"))
        case "type_text", "press_key", "get_ui_elements", "ax_press", "ax_set_value", "click_menu":
            guard let target = WindowCapture.resolvePid(pid: args["pid"] as? Int, app: targetApp) else {
                return .failure(L10n.text("No unique running application matches all supplied fields. Use list_windows and specify pid.", "无法唯一确定正在运行的应用。请用 list_windows 查找进程，再指定 pid。"))
            }
            let (pid, appName) = target
            StatusBarController.shared.beginActivity(app: appName, action: name)
            defer { StatusBarController.shared.endActivity() }
            if name == "type_text" || name == "press_key" {
                let windows = WindowCapture.listWindows().filter { $0.pid == pid && (wid == nil || Int($0.windowId) == wid) }
                guard windows.count == 1, let window = windows.first else {
                    return .failure(L10n.text("Specify a unique window_id belonging to the target process.", "请指定该进程下的一个 window_id。"))
                }
                WindowBadgeController.shared.showBadge(for: window, action: name)
                if let text = args["text"] as? String {
                    return .from(GhostInput.typeText(pid: pid, appName: appName, text: text, windowId: window.windowId))
                }
                guard let key = args["key"] as? String else { return .failure(L10n.text("Missing key.", "请指定按键 key。")) }
                return .from(GhostInput.pressKey(pid: pid, appName: appName, combo: key, windowId: window.windowId))
            }
            guard AXIsProcessTrusted() else { return .failure(L10n.text("Accessibility permission required.", "请在“系统设置 → 隐私与安全性 → 辅助功能”中授权。")) }
            if name == "get_ui_elements" {
                let depth = args["max_depth"] as? Int ?? (GhostInput.isElectronOrChromiumApp(pid: pid) ? 16 : 6)
                let elements = GhostInput.getUIElements(pid: pid, roleFilter: role, titleFilter: title, maxDepth: depth,
                                                        maxElements: args["max_elements"] as? Int ?? 80)
                return .json(["app": appName, "pid": Int(pid), "count": elements.count, "elements": elements])
            }
            WindowBadgeController.shared.showBadge(forApp: appName, action: name)
            if let path = args["path"] as? String { return .from(GhostInput.clickMenu(pid: pid, appName: appName, path: path)) }
            if let value = args["value"] as? String {
                return .from(GhostInput.axSetValue(pid: pid, appName: appName, title: title, roleFilter: role, value: value))
            }
            guard let title else { return .failure(L10n.text("Missing element title.", "请提供控件标题。")) }
            return .from(GhostInput.axPress(pid: pid, appName: appName, title: title, roleFilter: role))
        case "virtual_display_create":
            return .from(VirtualDisplayManager.shared.create(width: args["width"] as? Int ?? 1440,
                                                            height: args["height"] as? Int ?? 900, hiDPI: args["hidpi"] as? Bool ?? false))
        case "virtual_display_destroy":
            let result = VirtualDisplayManager.shared.destroy()
            return .json(result, isError: result["error"] != nil)
        case "chrome_name_session":
            let title = (args["name"] as? String).flatMap(ChromeTask.title)
            chromeTask.start(title)
            return .json(["group_name": title ?? "", "grouped_by_site": title == nil])
        case "chrome_list_tabs", "chrome_read_page", "chrome_open_tab", "chrome_close_tab", "chrome_click", "chrome_fill", "chrome_upload", "chrome_eval":
            StatusBarController.shared.beginActivity(app: "Chrome", action: name)
            defer { StatusBarController.shared.endActivity() }
            if name != "chrome_list_tabs" { WindowBadgeController.shared.showBadge(forApp: "Google Chrome", action: name) }
            let params = name == "chrome_open_tab" ? chromeTask.opening(args) : args
            return .from(ChromeBridge.call(action: String(name.dropFirst("chrome_".count)), params: params))
        default:
            return .failure(L10n.text("Unknown tool: \(name)", "未知工具：\(name)"))
        }
    }
}

// 原生宿主走长度前缀的二进制管道；MCP 走逐行 JSON。不要让两个入口共用 stdout 或菜单栏。
signal(SIGPIPE, SIG_IGN)
let arguments = Array(CommandLine.arguments.dropFirst())
if let option = arguments.first {
    do {
        switch option {
        case "--install-chrome-host", "--uninstall-chrome-host":
            try ChromeBridge.install(remove: option == "--uninstall-chrome-host")
        case ChromeBridge.origin:
            guard ChromeBridge.trustedChrome() else { throw ChromeBridge.BridgeError(L10n.text("Expected a Google Chrome native messaging connection.", "此入口只接受 Google Chrome 发起的原生通信连接。")) }
            try ChromeBridge.serve(path: ChromeBridge.socketPath())
        default:
            throw ChromeBridge.BridgeError(L10n.text("Usage: ghost-mac-mcp [--install-chrome-host | --uninstall-chrome-host]", "用法：ghost-mac-mcp [--install-chrome-host | --uninstall-chrome-host]"))
        }
        exit(EXIT_SUCCESS)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
