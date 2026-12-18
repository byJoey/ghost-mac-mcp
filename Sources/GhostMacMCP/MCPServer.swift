import Foundation
import AppKit
import CoreFoundation
import Darwin

struct MCPToolResult {
    let content: [[String: Any]]
    let isError: Bool

    static func text(_ str: String, isError: Bool = false) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": str]], isError: isError)
    }

    static func json(_ obj: Any, isError: Bool = false) -> MCPToolResult {
        if JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return .text(str, isError: isError)
        }
        return .text(L10n.text("{\"error\":\"Failed to serialize JSON\"}", "{\"error\":\"无法将结果转换为 JSON。\"}"), isError: true)
    }

    static func image(base64: String, mimeType: String, caption: String) -> MCPToolResult {
        MCPToolResult(content: [
            ["type": "text", "text": caption],
            ["type": "image", "data": base64, "mimeType": mimeType]
        ], isError: false)
    }
}

final class MCPServer {
    private let writeQueue = DispatchQueue(label: "ghost.mac.mcp.stdout")
    private let toolQueue = DispatchQueue(label: "ghost.mac.mcp.tools", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private enum RequestID: Hashable, Sendable { case text(String), integer(Int) }
    private enum CallState { case queued, running, uploading, cancelled }
    private let pendingLock = NSLock()
    private var pending: [RequestID: CallState] = [:]
    private let toolExecutor: (String, [String: Any]) -> MCPToolResult
    private let allowEval: Bool
    private let write: (Data) throws -> Void
    private var outputClosed = false
    static let maxRequestBytes = 1_048_576
    private static let preferredVersion = "2025-11-25"
    private static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", preferredVersion]

    init(toolExecutor: @escaping (String, [String: Any]) -> MCPToolResult,
         allowEval: Bool = ProcessInfo.processInfo.environment["GHOSTMAC_ALLOW_EVAL"] == "1",
         write: @escaping (Data) throws -> Void = { try FileHandle.standardOutput.write(contentsOf: $0) }) {
        self.toolExecutor = toolExecutor
        self.allowEval = allowEval
        self.write = write
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            self.serve {
                var count: Int
                repeat {
                    count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
                } while count < 0 && errno == EINTR
                return count > 0 ? Data(buffer.prefix(count)) : nil
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    // 管道可以把一个 UTF-8 字符拆成多段。按字节找换行，超长行只报一次，丢弃到下个换行再恢复。
    func serve(read: () -> Data?) {
        var line = Data()
        var discarding = false
        while let chunk = read(), !chunk.isEmpty {
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 0x0A) ?? chunk.endIndex
                if !discarding {
                    if end - start > Self.maxRequestBytes - line.count {
                        discarding = true
                        sendError(NSNull(), -32700, L10n.text("Request exceeds \(Self.maxRequestBytes) bytes.", "单条请求不能超过 \(Self.maxRequestBytes) 字节。"))
                    } else {
                        line.append(contentsOf: chunk[start..<end])
                    }
                }
                guard end < chunk.endIndex else { break }
                if !discarding { autoreleasepool { handleLine(line) } }
                discarding = false
                line.removeAll(keepingCapacity: true)
                start = end + 1
            }
        }
        if !discarding && !line.isEmpty { handleLine(line) }
        // 所有响应都同步写入，等待队尾就能保证 EOF 前已接收的请求都有回包。
        toolQueue.sync {}
    }

    private static func requestID(_ raw: Any?) -> RequestID? {
        if let text = raw as? String { return .text(text) }
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let id = n as? Int else { return nil }
        return .integer(id)
    }

    private func handleLine(_ line: Data) {
        guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) else { return }
        guard !line.contains(0), String(data: line, encoding: .utf8) != nil,
              let json = try? JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed]) else {
            return sendError(NSNull(), -32700, L10n.text("Parse error", "无法解析 JSON。"))
        }
        guard let req = json as? [String: Any], req["jsonrpc"] as? String == "2.0",
              let method = req["method"] as? String, !method.isEmpty else {
            return sendError(NSNull(), -32600, L10n.text("Invalid JSON-RPC request", "JSON-RPC 请求格式不正确。"))
        }
        // 上传在分块之间和最终交给网页前都能取消。已发出的系统事件不能撤销。
        guard let id = req["id"] else {
            if method == "notifications/cancelled", let params = req["params"] as? [String: Any],
               let key = Self.requestID(params["requestId"]) {
                pendingLock.withLock {
                    if pending[key] == .queued || pending[key] == .uploading { pending[key] = .cancelled }
                }
            }
            return
        }
        guard let key = Self.requestID(id) else {
            return sendError(NSNull(), -32600, L10n.text("Request ID must be a string or integer.", "请求 ID 必须是字符串或整数。"))
        }
        if pendingLock.withLock({ pending[key] != nil }) {
            return sendError(NSNull(), -32600, L10n.text("Duplicate outstanding request ID.", "已有相同 ID 的请求尚未完成。"))
        }
        guard req.keys.allSatisfy({ ["id", "jsonrpc", "method", "params"].contains($0) }) else {
            return sendError(id, -32600, L10n.text("Unexpected JSON-RPC request field.", "JSON-RPC 请求中有不支持的字段。"))
        }
        guard let params = (req["params"] ?? [String: Any]()) as? [String: Any] else {
            return sendError(id, -32602, L10n.text("params must be an object.", "params 必须是对象。"))
        }
        switch method {
        case "initialize":
            guard let version = params["protocolVersion"] as? String, !version.isEmpty else {
                return sendError(id, -32602, L10n.text("Missing protocolVersion.", "缺少 protocolVersion。"))
            }
            sendResult(id, [
                "protocolVersion": Self.versions.contains(version) ? version : Self.preferredVersion,
                "capabilities": ["tools": [String: Any]()],
                "instructions": L10n.text(
                    "At the start of each Chrome task, call chrome_name_session before opening tabs. Give it a short, task-specific name in the user's language, starting with a relevant icon. Use a new session for each new task. Never include secrets or personal details.",
                    "开始新的 Chrome 任务时，在打开标签页前先调用 chrome_name_session。用用户的语言写简短的任务名，开头放一个相关图标，例如“查东京机票”“核对账单”。每个新任务命名一次，不要写入隐私信息。"),
                "serverInfo": ["name": "ghost-mac-mcp", "version": "1.1.0"]
            ])
        case "ping":
            sendResult(id, [:])
        case "tools/list":
            sendResult(id, ["tools": Self.toolDefinitions()])
        case "tools/call":
            guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }),
                  let name = params["name"] as? String,
                  let args = (params["arguments"] ?? [String: Any]()) as? [String: Any] else {
                return sendError(id, -32602, L10n.text("Expected a tool name and an arguments object.", "请用 name 指定工具名，并用 arguments 对象传入参数。"))
            }
            if let problem = Self.validationError(name: name, args: args) {
                return sendError(id, -32602, problem)
            }
            if name == "chrome_eval" && !allowEval {
                let denied = MCPToolResult.text(L10n.text("chrome_eval is disabled. Start GhostMac with GHOSTMAC_ALLOW_EVAL=1 to enable it.", "chrome_eval 已停用。要启用它，请设置 GHOSTMAC_ALLOW_EVAL=1 后重启 GhostMac。"), isError: true)
                return sendResult(id, ["content": denied.content, "isError": true])
            }
            let stamp = ControlGate.snapshot()
            // 只有读取线程入队。取消项等串行队列取走后才释放名额，避免反复提交再取消撑大队列。
            let accepted = pendingLock.withLock {
                guard pending.count < 16 else { return false }
                pending[key] = .queued
                return true
            }
            guard accepted else {
                return sendError(id, -32000, L10n.text("Tool queue full. Retry after an outstanding call finishes.", "工具队列已满，等当前调用完成后再试。"))
            }
            toolQueue.async {
                defer { self.pendingLock.withLock { self.pending[key] = nil } }
                guard !self.writeQueue.sync(execute: { self.outputClosed }) else { return }
                let ready = self.pendingLock.withLock {
                    guard self.pending[key] == .queued else { return false }
                    self.pending[key] = name == "chrome_upload" ? .uploading : .running
                    return true
                }
                guard ready else { return }
                var control = stamp
                if name == "chrome_upload" {
                    control.cancelled = { self.pendingLock.withLock { self.pending[key] == .cancelled } }
                }
                let result = ControlGate.run(control) { self.toolExecutor(name, args) }
                if control.cancelled() { return }
                self.sendResult(id, ["content": result.content, "isError": result.isError])
            }
        default:
            sendError(id, -32601, L10n.text("Method not found", "找不到请求的方法。"))
        }
    }

    private func sendError(_ id: Any, _ code: Int, _ message: String) {
        sendResponse(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func sendResult(_ id: Any, _ result: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(result) else {
            return sendError(id, -32603, L10n.text("Could not encode result.", "无法将结果编码为 JSON。"))
        }
        sendResponse(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func sendResponse(_ response: [String: Any]) {
        writeQueue.sync {
            guard !outputClosed else { return }
            do {
                var data = try JSONSerialization.data(withJSONObject: response)
                data.append(0x0A)
                try write(data)
            } catch {
                outputClosed = true
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        }
    }

    // Foundation 会把布尔值桥接成 NSNumber，不能把 true 当作进程号、坐标或标签 ID。
    private static func number(_ value: Any) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let d = n as? Double, d.isFinite else { return nil }
        return d
    }

    static func validationError(name: String, args: [String: Any]) -> String? {
        guard let tool = definitions.first(where: { $0["name"] as? String == name }),
              let schema = tool["inputSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: [String: Any]] else { return L10n.text("Unknown tool.", "找不到指定的工具。") }
        for key in schema["required"] as? [String] ?? [] where args[key] == nil {
            return L10n.text("Missing required argument: \(key).", "缺少必填参数 \(key)。")
        }
        for (key, value) in args {
            guard let field = properties[key] else { return L10n.text("Unknown argument: \(key).", "不支持参数 \(key)。") }
            let problem = L10n.text("Invalid \(key) for \(name). Check the tool's input schema.", "\(name) 的参数 \(key) 无效，请核对工具说明中的类型和取值范围。")
            switch field["type"] as? String {
            case "boolean":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return problem }
            case "integer", "number":
                guard let n = number(value) else { return problem }
                if field["type"] as? String == "integer", (value as? NSNumber) as? Int == nil { return problem }
                if let min = field["minimum"] as? Int, n < Double(min) { return problem }
                if let max = field["maximum"] as? Int, n > Double(max) { return problem }
            case "string":
                guard let text = value as? String else { return problem }
                if let values = field["enum"] as? [String], !values.contains(text) { return problem }
                if let min = field["minLength"] as? Int, text.unicodeScalars.count < min { return problem }
                if let max = field["maxLength"] as? Int, text.utf16.count > max { return problem }
                if field["pattern"] as? String == #"\S"#, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return problem }
            case "array":
                // 具体条目由对应工具在操作前检查。
                guard value is [Any] else { return problem }
            default:
                return problem
            }
        }
        if let alternatives = schema["anyOf"] as? [[String: [String]]],
           !alternatives.contains(where: { ($0["required"] ?? []).allSatisfy { args[$0] != nil } }) {
            let options = alternatives.flatMap { $0["required"] ?? [] }.joined(separator: L10n.text(" or ", " 或 "))
            return L10n.text("Specify \(options).", "请指定 \(options)。")
        }
        let hasX = args["x"] != nil, hasY = args["y"] != nil
        if hasX != hasY { return L10n.text("Provide both x and y.", "请同时提供 x 和 y。") }
        if (name == "click_window" || name == "scroll_window") && (args["relative"] as? Bool ?? true),
           ["x", "y"].contains(where: { (args[$0] as? NSNumber)?.doubleValue ?? 0 < 0 }) {
            return L10n.text("Window-relative coordinates must be nonnegative.", "相对窗口的坐标不能为负数。")
        }
        switch name {
        case "click_window":
            if args["delivery"] as? String == "ax", (args["click_count"] as? Int ?? 1) != 1 || args["focus"] as? Bool == true {
                return L10n.text("AX delivery requires a single click without focus.", "ax 只支持单击，请设置 click_count=1 和 focus=false。")
            }
        case "move_window":
            if hasX == (args["to_virtual_display"] as? Bool == true) { return L10n.text("Specify x/y or to_virtual_display=true, not both.", "请提供 x 和 y，或设置 to_virtual_display=true，两者只能选一个。") }
        case "click_menu":
            if let path = args["path"] as? String, path.components(separatedBy: ">").contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return L10n.text("Menu path contains an empty component.", "菜单路径中的每一级都要有名称。")
            }
        case "chrome_click":
            if (args["selector"] == nil) == (args["text"] == nil) { return L10n.text("Specify exactly one of selector or text.", "selector 和 text 必须填一个，不能同时填写。") }
        case "chrome_upload":
            guard ChromeUpload.validPaths(args["paths"]) else {
                return L10n.text("Provide 1–16 absolute file paths in paths.", "请在 paths 中填写 1 到 16 个文件的绝对路径。")
            }
        case "chrome_name_session":
            if let name = args["name"] as? String, ChromeTask.title(name) == nil {
                return L10n.text("Use a specific task name of up to 48 characters, or omit name to reset.", "请用不超过 48 个字符的具体任务名；省略 name 可恢复按站点分组。")
            }
        case "chrome_open_tab":
            if let title = args["group_name"] as? String, title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "ai", ChromeTask.title(title) == nil {
                return L10n.text("Invalid group_name. Use up to 48 characters.", "group_name 无效，请用不超过 48 个字符的短标题。")
            }
            guard let raw = args["url"] as? String, let url = URLComponents(string: raw),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host, !host.isEmpty, url.url != nil else { return L10n.text("Provide an HTTP or HTTPS URL with a host.", "请提供带主机名的 HTTP 或 HTTPS 网址。") }
        default:
            break
        }
        return nil
    }

    private static let definitions = makeDefinitions(chinese: L10n.chinese)

    static func toolDefinitions(chinese: Bool = L10n.chinese) -> [[String: Any]] {
        chinese == L10n.chinese ? definitions : makeDefinitions(chinese: chinese)
    }

    // 两种语言共用同一份参数声明。只切换说明文字，不翻译协议字段、工具名和枚举值。
    private static func makeDefinitions(chinese: Bool) -> [[String: Any]] {
        func text(_ english: String, _ chineseText: String) -> String { chinese ? chineseText : english }
        typealias Field = [String: Any]
        typealias Fields = [String: Field]
        func tool(_ name: String, _ description: String, _ fields: Fields = [:], _ required: [String] = [],
                  constraints: Field = [:]) -> Field {
            var input: Field = ["type": "object", "properties": fields, "additionalProperties": false]
            if !required.isEmpty { input["required"] = required }
            input.merge(constraints) { first, _ in first }
            return ["name": name, "description": description, "inputSchema": input]
        }
        func integer(_ description: String, _ min: Int, _ max: Int) -> Field {
            ["type": "integer", "minimum": min, "maximum": max, "description": description]
        }
        func label(_ description: String) -> Field {
            ["type": "string", "pattern": #"\S"#, "description": description]
        }
        func flag(_ description: String, _ value: Bool = false) -> Field {
            ["type": "boolean", "default": value, "description": description]
        }
        func target(_ id: String) -> Field {
            ["anyOf": [["required": [id]], ["required": ["app"]]]]
        }
        let maxInt32 = Int(Int32.max)
        let app = label(text("Application name or bundle ID. Use an ID if multiple targets match.", "应用名称或包标识符。匹配到多个目标时，请用 ID 指定。"))
        let windowID = integer(text("Window ID from list_windows.", "list_windows 返回的窗口 ID。"), 1, Int(UInt32.max))
        let window = ["app": app, "window_id": windowID]
        let process = ["app": app, "pid": integer(text("Process ID from list_windows.", "list_windows 返回的进程 ID。"), 1, maxInt32)]
        let tabID = integer(text("Tab ID from chrome_list_tabs.", "chrome_list_tabs 返回的标签页 ID。"), 1, maxInt32)
        func axis(_ description: String) -> Field {
            ["type": "number", "minimum": Int(Int32.min), "maximum": maxInt32, "description": description]
        }
        let pointer: Fields = ["x": axis(text("Horizontal coordinate.", "水平坐标。")), "y": axis(text("Vertical coordinate.", "垂直坐标。")),
                               "relative": flag(text("Use coordinates relative to the window's top-left corner.", "以窗口左上角为坐标原点。设为 false 时使用屏幕坐标。"), true)]
        let role = label(text("Accessibility role, e.g. AXButton.", "辅助功能角色，例如 AXButton。"))
        let title = label(text("Element title, description or value to match.", "要匹配的控件标题、描述或值。"))
        let value: Field = ["type": "string", "description": text("Text to write. An empty string clears the field.", "要写入的文本。传入空字符串可清空输入框。")]
        let selector = label(text("CSS selector matching a single visible element.", "只匹配一个可见元素的 CSS 选择器。"))
        let windowTarget = target("window_id"), appTarget = target("pid")
        func combine(_ groups: Fields...) -> Fields {
            groups.reduce(into: Fields()) { fields, group in fields.merge(group) { _, next in next } }
        }
        return [
            tool("check_permissions", text("Check Accessibility, Screen Recording, pause state, virtual display and Chrome bridge status.", "检查辅助功能和录屏权限，查看暂停状态、虚拟副屏和 Chrome 连接状态。")),
            tool("list_windows", text("List windows with their IDs, PIDs, bounds, titles and on-screen state.", "列出窗口 ID、进程 ID、位置、尺寸、标题，以及窗口是否在屏幕上显示。"), ["app": app]),
            tool("screenshot_window", text("Capture one window in the background. Returns a capture_id for computer_actions and scale factors for window coordinates.", "在后台截取一个窗口，返回供 computer_actions 使用的 capture_id，以及把截图像素换算为窗口坐标的比例。"), combine(window, [
                "title": label(text("Window title filter.", "按窗口标题筛选。")), "max_dimension": integer(text("Maximum image dimension in pixels (default 1440).", "截图长边的像素上限，默认 1440。"), 256, 4096)
            ]), constraints: windowTarget),
            tool("click_window", text("Click a point inside the target window. Auto uses PID events for native apps and a single background AX action for Chromium/Electron. It never falls back to HID.", "点击目标窗口内的指定位置。auto 向原生应用的进程发送事件，对 Chromium 和 Electron 只执行一次后台 AX 操作。失败时不会改用 hid。"), combine(window, pointer, [
                "button": ["type": "string", "enum": ["left", "right"], "default": "left", "description": text("Mouse button, left by default.", "鼠标按键，默认左键。") ],
                "click_count": integer(text("Number of clicks (default 1). AX supports one click only.", "点击次数，默认 1。ax 只支持单击。"), 1, 3),
                "focus": flag(text("Activate the application first. Not allowed with AX delivery.", "点击前先激活应用。使用 ax 时不能启用。")),
                "delivery": ["type": "string", "enum": ["auto", "pid", "hid", "ax"], "default": "auto",
                             "description": text("Use ax for a single background action. Explicit hid moves the physical cursor and requires an unobstructed foreground target. GhostMac display windows reject hid and focus=true.", "ax 用于后台单击。显式指定 hid 会移动真实鼠标指针，要求目标在前台且无遮挡。GhostMac 虚拟副屏上的窗口不接受 hid 或 focus=true。")]
            ]), ["x", "y"], constraints: windowTarget),
            tool("scroll_window", text("Scroll at x/y in the target window. Omit both to scroll at the center.", "在目标窗口的 x、y 位置滚动。两个坐标都不填时，在窗口中心滚动。"), combine(window, pointer, [
                "delta_y": integer(text("Lines to scroll vertically. Positive is up.", "垂直滚动行数，正数向上。"), Int(Int32.min), maxInt32),
                "delta_x": integer(text("Lines to scroll horizontally (default 0).", "水平滚动行数，默认 0。"), Int(Int32.min), maxInt32)
            ]), ["delta_y"], constraints: windowTarget.merging(["dependentRequired": ["x": ["y"], "y": ["x"]]]) { a, _ in a }),
            tool("type_text", text("Type Unicode text into the target process. Specify window_id to select a window of that process.", "向目标进程输入 Unicode 文本。可用 window_id 指定该进程的窗口。"), combine(process, [
                "window_id": windowID, "text": ["type": "string", "minLength": 1, "maxLength": 4096, "description": text("Text to type, up to 4096 UTF-16 code units per call.", "要输入的文本，每次最多 4096 个 UTF-16 代码单元。")]
            ]), ["text"], constraints: appTarget),
            tool("press_key", text("Send a key or shortcut to the target process. Specify window_id to select a window of that process.", "向目标进程发送按键或快捷键。可用 window_id 指定该进程的窗口。"), combine(process, [
                "window_id": windowID, "key": label(text("Key or shortcut, e.g. Return or cmd+shift+u.", "按键或快捷键，例如 Return 或 cmd+shift+u。"))
            ]), ["key"], constraints: appTarget),
            tool("get_ui_elements", text("Read the target application's Accessibility tree without activating it.", "读取目标应用的辅助功能树，不激活应用。"), combine(process, [
                "role": role, "title": title, "max_depth": integer(text("Traversal depth (default 16 for Chromium/Electron and 6 otherwise).", "遍历深度。Chromium 和 Electron 默认 16 层，其他应用默认 6 层。"), 1, 24),
                "max_elements": integer(text("Maximum number of matches (default 80).", "最多返回的匹配项数，默认 80。"), 1, 200)
            ]), constraints: appTarget),
            tool("ax_press", text("Press a unique Accessibility element, preferring an exact match.", "通过辅助功能按下匹配的控件。优先精确匹配，只在目标唯一时执行。"), combine(process, ["title": title, "role": role]), ["title"], constraints: appTarget),
            tool("click_menu", text("Choose a menu item by exact menu titles.", "逐级按完整菜单名称查找并选择菜单项。"), combine(process, ["path": label(text("Menu path, e.g. View > Scientific.", "菜单路径，例如“显示 > 科学型”。请使用目标应用实际显示的菜单名称。"))]), ["path"], constraints: appTarget),
            tool("ax_set_value", text("Set the value of a unique editable Accessibility field.", "通过辅助功能向唯一匹配的可编辑控件写入文本。"), combine(process, ["role": role, "title": title, "value": value]), ["value"], constraints: appTarget),
            tool("virtual_display_create", text("Create a background-only virtual display against an existing screen, away from the Dock edge. Choose a smaller size if no edge fits.", "在已有屏幕旁创建仅供后台操作的虚拟副屏，避开程序坞所在的边。没有足够空间时，请缩小副屏尺寸。"), [
                "width": integer(text("Logical width (default 1440).", "逻辑宽度，默认 1440。"), 800, 3840), "height": integer(text("Logical height (default 900).", "逻辑高度，默认 900。"), 600, 2160),
                "hidpi": flag(text("Enable HiDPI mode.", "启用 HiDPI 模式。"))
            ]),
            tool("virtual_display_destroy", text("Destroy the virtual display created by this server.", "关闭当前服务创建的虚拟副屏。")),
            tool("move_window", text("Move a window to screen coordinates x/y or set to_virtual_display=true. Choose one destination.", "移动窗口。用 x 和 y 指定屏幕位置，或设 to_virtual_display=true 移到虚拟副屏。只能选一种方式。"), combine(window, [
                "x": axis(text("Screen X coordinate.", "屏幕横坐标。")), "y": axis(text("Screen Y coordinate.", "屏幕纵坐标。")),
                "to_virtual_display": flag(text("Move the window to the virtual display.", "把窗口移到虚拟副屏。"))
            ]), constraints: windowTarget),
            tool("chrome_name_session", text("Start a new Chrome task before opening tabs. Tabs opened in this task share a group across sites. Omit name to reset to site grouping. Existing tabs are not moved or renamed.", "在开页前为新的 Chrome 任务命名。同一任务跨站共用标签组。省略 name 可恢复按站点分组，已有标签页不移动、不改名。"), [
                "name": label(text("A short task label in the user's language, prefixed with a relevant emoji, e.g. Compare flights. Do not include personal data.", "用用户的语言写具体任务名，前面加相关图标，例如“对比东京机票”。不要带个人信息。"))
            ]),
            tool("chrome_list_tabs", text("List open Chrome tabs through the paired extension.", "通过已连接的扩展列出 Chrome 打开的标签页。")),
            tool("chrome_open_tab", text("Open an HTTP or HTTPS URL in the background. First name each task with chrome_name_session, or supply group_name.", "默认在后台打开 HTTP 或 HTTPS 网页。每项任务首次开页前请调用 chrome_name_session，或直接填写 group_name。"), [
                "url": label(text("HTTP or HTTPS URL.", "HTTP 或 HTTPS 网址。")), "active": flag(text("Activate the new tab.", "切换到新标签页。")),
                "grouped": flag(text("Place the new tab in a tab group.", "将新标签页放入标签组。"), true), "group_name": label(text("Optional short task label for this tab. Overrides the session name. Without either, use the site hostname.", "本页的任务短名，优先于会话名。两者都没填时按站点域名分组。"))
            ], ["url"]),
            tool("chrome_close_tab", text("Close the specified Chrome tab.", "关闭指定的 Chrome 标签页。"), ["tab_id": tabID], ["tab_id"]),
            tool("chrome_read_page", text("Read visible text, interactive elements and file_inputs, including hidden file inputs. Use the returned document_id for chrome_upload. Omit tab_id only if there is one active tab.", "读取可见文本、交互元素和文件选择框 file_inputs，包括隐藏的文件框。上传时使用返回的 document_id。只有一个活动标签页时才能省略 tab_id。"), [
                "tab_id": tabID, "max_chars": integer(text("Maximum text characters (default 4000).", "最多返回的文本字符数，默认 4000。"), 1, 50_000)
            ]),
            tool("chrome_click", text("Click a unique visible element by selector or exact text. Specify only one.", "用 CSS 选择器或完整文本定位并点击唯一匹配的可见元素。两种定位方式只能选一种。"), [
                "tab_id": tabID, "selector": selector, "text": label(text("Visible text (case-insensitive).", "页面显示的文本，不区分大小写。"))
            ], ["tab_id"], constraints: ["oneOf": [["required": ["selector"]], ["required": ["text"]]]]),
            tool("chrome_fill", text("Fill an input or textarea and dispatch input and change events.", "填写单行或多行输入框，并触发 input 和 change 事件。"), ["tab_id": tabID, "selector": selector, "value": value], ["tab_id", "selector", "value"]),
            tool("chrome_upload", text("Set a file input in the background without opening a picker. Only send files the user approved to the intended site. Use chrome_read_page first. Some sites upload immediately. This does not click Submit or confirm server receipt.", "在后台选择文件，不弹系统选框。先用 chrome_read_page 确认目标页面，只把用户指定的文件交给指定网站。有的网站选好就开始上传。工具不会点击提交，成功只表示已把文件交给网页。"), [
                "tab_id": tabID,
                "document_id": label(text("document_id from chrome_read_page. Read again after navigation.", "chrome_read_page 返回的 document_id。跳转后需重新读取。")),
                "selector": label(text("Unique input[type=file] selector from file_inputs. Hidden inputs work.", "file_inputs 里唯一匹配文件框的 CSS 选择器，支持隐藏文件框。")),
                "paths": ["type": "array", "minItems": 1, "maxItems": ChromeUpload.maxFiles,
                          "items": ["type": "string", "pattern": "^/"],
                          "description": text("Absolute paths of local files in selection order. Up to 512 MiB total. Multiple files require a multiple input.", "按选择顺序填写本地文件的绝对路径，合计不超过 512 MiB。多个文件需要文件框支持多选。")]
            ], ["tab_id", "document_id", "selector", "paths"]),
            tool("chrome_eval", text("Evaluate JavaScript in the specified Chrome tab. Disabled unless GHOSTMAC_ALLOW_EVAL=1.", "在指定的 Chrome 标签页执行 JavaScript。默认停用，设置 GHOSTMAC_ALLOW_EVAL=1 后才能使用。"), [
                "tab_id": tabID, "expression": label(text("JavaScript expression or function body.", "JavaScript 表达式或函数体。"))
            ], ["tab_id", "expression"]),
            ToolLocalization.computerActions(chinese: chinese)
        ]
    }
}
