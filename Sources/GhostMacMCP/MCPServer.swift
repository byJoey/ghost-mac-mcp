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
        return .text("{\"error\":\"Failed to serialize JSON\"}", isError: true)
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
    private enum CallState { case queued, running, cancelled }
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
                        sendError(NSNull(), -32700, "Request exceeds \(Self.maxRequestBytes) bytes.")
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
            return sendError(NSNull(), -32700, "Parse error")
        }
        guard let req = json as? [String: Any], req["jsonrpc"] as? String == "2.0",
              let method = req["method"] as? String, !method.isEmpty else {
            return sendError(NSNull(), -32600, "Invalid JSON-RPC request")
        }
        // 取消仅作用于尚未执行的请求，已发出的系统事件不能撤销。所有通知均不回包。
        guard let id = req["id"] else {
            if method == "notifications/cancelled", let params = req["params"] as? [String: Any],
               let key = Self.requestID(params["requestId"]) {
                pendingLock.withLock {
                    if pending[key] == .queued { pending[key] = .cancelled }
                }
            }
            return
        }
        guard let key = Self.requestID(id) else {
            return sendError(NSNull(), -32600, "Request ID must be a string or integer.")
        }
        if pendingLock.withLock({ pending[key] != nil }) {
            return sendError(NSNull(), -32600, "Duplicate outstanding request ID.")
        }
        guard req.keys.allSatisfy({ ["id", "jsonrpc", "method", "params"].contains($0) }) else {
            return sendError(id, -32600, "Unexpected JSON-RPC request field.")
        }
        guard let params = (req["params"] ?? [String: Any]()) as? [String: Any] else {
            return sendError(id, -32602, "params must be an object.")
        }
        switch method {
        case "initialize":
            guard let version = params["protocolVersion"] as? String, !version.isEmpty else {
                return sendError(id, -32602, "Missing protocolVersion.")
            }
            sendResult(id, [
                "protocolVersion": Self.versions.contains(version) ? version : Self.preferredVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "ghost-mac-mcp", "version": "0.3.0"]
            ])
        case "ping":
            sendResult(id, [:])
        case "tools/list":
            sendResult(id, ["tools": Self.toolDefinitions()])
        case "tools/call":
            guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }),
                  let name = params["name"] as? String,
                  let args = (params["arguments"] ?? [String: Any]()) as? [String: Any] else {
                return sendError(id, -32602, "Expected a tool name and an arguments object.")
            }
            if let problem = Self.validationError(name: name, args: args) {
                return sendError(id, -32602, problem)
            }
            if name == "chrome_eval" && !allowEval {
                let denied = MCPToolResult.text("chrome_eval is disabled. Start GhostMac with GHOSTMAC_ALLOW_EVAL=1 to enable it.", isError: true)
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
                return sendError(id, -32000, "Tool queue full. Retry after an outstanding call finishes.")
            }
            toolQueue.async {
                defer { self.pendingLock.withLock { self.pending[key] = nil } }
                guard !self.writeQueue.sync(execute: { self.outputClosed }) else { return }
                let ready = self.pendingLock.withLock {
                    guard self.pending[key] == .queued else { return false }
                    self.pending[key] = .running
                    return true
                }
                guard ready else { return }
                let result = ControlGate.run(stamp) { self.toolExecutor(name, args) }
                self.sendResult(id, ["content": result.content, "isError": result.isError])
            }
        default:
            sendError(id, -32601, "Method not found")
        }
    }

    private func sendError(_ id: Any, _ code: Int, _ message: String) {
        sendResponse(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func sendResult(_ id: Any, _ result: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(result) else {
            return sendError(id, -32603, "Could not encode result.")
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
              let properties = schema["properties"] as? [String: [String: Any]] else { return "Unknown tool." }
        for key in schema["required"] as? [String] ?? [] where args[key] == nil {
            return "Missing required argument: \(key)."
        }
        for (key, value) in args {
            guard let field = properties[key] else { return "Unknown argument: \(key)." }
            let problem = "Invalid \(key) for \(name). Check the tool's input schema."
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
                // 每一步的动作、顺序和目标由 ComputerActions 在任何副作用之前统一检查。
                guard value is [Any] else { return problem }
            default:
                return problem
            }
        }
        if let alternatives = schema["anyOf"] as? [[String: [String]]],
           !alternatives.contains(where: { ($0["required"] ?? []).allSatisfy { args[$0] != nil } }) {
            return "Specify \(alternatives.flatMap { $0["required"] ?? [] }.joined(separator: " or "))."
        }
        let hasX = args["x"] != nil, hasY = args["y"] != nil
        if hasX != hasY { return "Provide both x and y." }
        if (name == "click_window" || name == "scroll_window") && (args["relative"] as? Bool ?? true),
           ["x", "y"].contains(where: { (args[$0] as? NSNumber)?.doubleValue ?? 0 < 0 }) {
            return "Window-relative coordinates must be nonnegative."
        }
        switch name {
        case "click_window":
            if args["delivery"] as? String == "ax", (args["click_count"] as? Int ?? 1) != 1 || args["focus"] as? Bool == true {
                return "AX delivery requires a single click without focus."
            }
        case "move_window":
            if hasX == (args["to_virtual_display"] as? Bool == true) { return "Specify x/y or to_virtual_display=true, not both." }
        case "click_menu":
            if let path = args["path"] as? String, path.components(separatedBy: ">").contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return "Menu path contains an empty component."
            }
        case "chrome_click":
            if (args["selector"] == nil) == (args["text"] == nil) { return "Specify exactly one of selector or text." }
        case "chrome_open_tab":
            guard let raw = args["url"] as? String, let url = URLComponents(string: raw),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host, !host.isEmpty, url.url != nil else { return "Provide an HTTP or HTTPS URL with a host." }
        default:
            break
        }
        return nil
    }

    static func toolDefinitions() -> [[String: Any]] { definitions }

    // 参数的类型、枚举、数值范围与必填项以同一份声明为准，避免工具列表和执行逻辑各写一套。
    private static let definitions: [[String: Any]] = {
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
        let app = label("Application name or bundle ID. Use an ID if multiple targets match.")
        let windowID = integer("Window ID from list_windows.", 1, Int(UInt32.max))
        let window = ["app": app, "window_id": windowID]
        let process = ["app": app, "pid": integer("Process ID from list_windows.", 1, maxInt32)]
        let tabID = integer("Tab ID from chrome_list_tabs.", 1, maxInt32)
        let axis: Field = ["type": "number", "minimum": Int(Int32.min), "maximum": maxInt32]
        let pointer: Fields = ["x": axis, "y": axis, "relative": flag("Use coordinates relative to the window's top-left corner.", true)]
        let role = label("Accessibility role, e.g. AXButton.")
        let title = label("Element title, description or value to match.")
        let value: Field = ["type": "string", "description": "Text to write. An empty string clears the field."]
        let selector = label("CSS selector matching a single visible element.")
        let windowTarget = target("window_id"), appTarget = target("pid")
        func combine(_ groups: Fields...) -> Fields {
            groups.reduce(into: Fields()) { fields, group in fields.merge(group) { _, next in next } }
        }
        return [
            tool("check_permissions", "Check Accessibility, Screen Recording, pause state, virtual display and Chrome bridge status."),
            tool("list_windows", "List windows with their IDs, PIDs, bounds, titles and on-screen state.", ["app": app]),
            tool("screenshot_window", "Capture one window in the background. Returns a capture_id for computer_actions and scale factors for window coordinates.", combine(window, [
                "title": label("Window title filter."), "max_dimension": integer("Maximum image dimension in pixels (default 1440).", 256, 4096)
            ]), constraints: windowTarget),
            tool("click_window", "Click a point inside the target window. Auto uses PID events for native apps and a single background AX action for Chromium/Electron. It never falls back to HID.", combine(window, pointer, [
                "button": ["type": "string", "enum": ["left", "right"], "default": "left"],
                "click_count": integer("Number of clicks (default 1). AX supports one click only.", 1, 3),
                "focus": flag("Activate the application first. Not allowed with AX delivery."),
                "delivery": ["type": "string", "enum": ["auto", "pid", "hid", "ax"], "default": "auto",
                             "description": "Use ax for a single background action. Explicit hid moves the physical cursor and requires an unobstructed foreground target."]
            ]), ["x", "y"], constraints: windowTarget),
            tool("scroll_window", "Scroll at x/y in the target window. Omit both to scroll at the center.", combine(window, pointer, [
                "delta_y": integer("Lines to scroll vertically. Positive is up.", Int(Int32.min), maxInt32),
                "delta_x": integer("Lines to scroll horizontally (default 0).", Int(Int32.min), maxInt32)
            ]), ["delta_y"], constraints: windowTarget.merging(["dependentRequired": ["x": ["y"], "y": ["x"]]]) { a, _ in a }),
            tool("type_text", "Type Unicode text into the target process. Specify window_id to select a window of that process.", combine(process, [
                "window_id": windowID, "text": ["type": "string", "minLength": 1, "maxLength": 4096, "description": "Text to type, up to 4096 UTF-16 code units per call."]
            ]), ["text"], constraints: appTarget),
            tool("press_key", "Send a key or shortcut to the target process. Specify window_id to select a window of that process.", combine(process, [
                "window_id": windowID, "key": label("Key or shortcut, e.g. Return or cmd+shift+u.")
            ]), ["key"], constraints: appTarget),
            tool("get_ui_elements", "Read the target application's Accessibility tree without activating it.", combine(process, [
                "role": role, "title": title, "max_depth": integer("Traversal depth (default 16 for Chromium/Electron and 6 otherwise).", 1, 24),
                "max_elements": integer("Maximum number of matches (default 80).", 1, 200)
            ]), constraints: appTarget),
            tool("ax_press", "Press a unique Accessibility element, preferring an exact match.", combine(process, ["title": title, "role": role]), ["title"], constraints: appTarget),
            tool("click_menu", "Choose a menu item by exact menu titles.", combine(process, ["path": label("Menu path, e.g. View > Scientific.")]), ["path"], constraints: appTarget),
            tool("ax_set_value", "Set the value of a unique editable Accessibility field.", combine(process, ["role": role, "title": title, "value": value]), ["value"], constraints: appTarget),
            tool("virtual_display_create", "Create a software virtual display.", [
                "width": integer("Logical width (default 1440).", 800, 3840), "height": integer("Logical height (default 900).", 600, 2160),
                "hidpi": flag("Enable HiDPI mode.")
            ]),
            tool("virtual_display_destroy", "Destroy the virtual display created by this server."),
            tool("move_window", "Move a window to screen coordinates x/y or set to_virtual_display=true. Choose one destination.", combine(window, [
                "x": axis, "y": axis, "to_virtual_display": flag("Move the window to the virtual display.")
            ]), constraints: windowTarget),
            tool("chrome_list_tabs", "List open Chrome tabs through the paired extension."),
            tool("chrome_open_tab", "Open an HTTP or HTTPS URL in Chrome in the background by default.", [
                "url": label("HTTP or HTTPS URL."), "active": flag("Activate the new tab."),
                "grouped": flag("Place the new tab in a tab group.", true), "group_name": label("Tab group name (default AI).")
            ], ["url"]),
            tool("chrome_close_tab", "Close the specified Chrome tab.", ["tab_id": tabID], ["tab_id"]),
            tool("chrome_read_page", "Read visible text and interactive elements. Omit tab_id only if there is one active tab.", [
                "tab_id": tabID, "max_chars": integer("Maximum text characters (default 4000).", 1, 50_000)
            ]),
            tool("chrome_click", "Click a unique visible element by selector or exact text. Specify only one.", [
                "tab_id": tabID, "selector": selector, "text": label("Visible text (case-insensitive).")
            ], ["tab_id"], constraints: ["oneOf": [["required": ["selector"]], ["required": ["text"]]]]),
            tool("chrome_fill", "Fill an input or textarea and dispatch input and change events.", ["tab_id": tabID, "selector": selector, "value": value], ["tab_id", "selector", "value"]),
            tool("chrome_eval", "Evaluate JavaScript in the specified Chrome tab. Disabled unless GHOSTMAC_ALLOW_EVAL=1.", [
                "tab_id": tabID, "expression": label("JavaScript expression or function body.")
            ], ["tab_id", "expression"]),
            ComputerActions.definition
        ]
    }()
}
