import Foundation
import AppKit

struct MCPToolResult {
    let content: [[String: Any]]
    let isError: Bool

    static func text(_ str: String, isError: Bool = false) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": str]], isError: isError)
    }

    static func json(_ obj: Any, isError: Bool = false) -> MCPToolResult {
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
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
    private let toolExecutor: (String, [String: Any]) -> MCPToolResult

    init(toolExecutor: @escaping (String, [String: Any]) -> MCPToolResult) {
        self.toolExecutor = toolExecutor
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.readLoop()
        }
    }

    private func readLoop() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            handleRequest(req)
        }
        // stdin closed -> exit cleanly
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    private func sendResponse(_ dict: [String: Any]) {
        writeQueue.async {
            guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
                  var line = String(data: data, encoding: .utf8) else { return }
            line.append("\n")
            if let outData = line.data(using: .utf8) {
                FileHandle.standardOutput.write(outData)
            }
        }
    }

    private func handleRequest(_ req: [String: Any]) {
        let id = req["id"]
        guard let method = req["method"] as? String else { return }

        // Notifications have no id
        if id == nil {
            return
        }

        switch method {
        case "initialize":
            let params = req["params"] as? [String: Any]
            let clientVersion = params?["protocolVersion"] as? String ?? "2024-11-05"
            let result: [String: Any] = [
                "protocolVersion": clientVersion,
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": "ghost-mac-mcp",
                    "version": "0.2.2"
                ]
            ]
            sendResponse(["jsonrpc": "2.0", "id": id!, "result": result])

        case "ping":
            sendResponse(["jsonrpc": "2.0", "id": id!, "result": [:]])

        case "tools/list":
            sendResponse(["jsonrpc": "2.0", "id": id!, "result": ["tools": Self.toolDefinitions()]])

        case "tools/call":
            let params = req["params"] as? [String: Any] ?? [:]
            guard let name = params["name"] as? String else {
                sendResponse([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "error": ["code": -32602, "message": "Missing tool name"]
                ])
                return
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                let toolResult = self.toolExecutor(name, args)
                self.sendResponse([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "result": [
                        "content": toolResult.content,
                        "isError": toolResult.isError
                    ]
                ])
            }

        default:
            sendResponse([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ])
        }
    }

    static func toolDefinitions() -> [[String: Any]] {
        return [
            [
                "name": "check_permissions",
                "description": "Check macOS Accessibility and Screen Recording permission status, plus whether GhostMac is currently paused by the user.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "list_windows",
                "description": "List windows with window_id, pid, app name, title, bounds, and on_screen status. Does not disturb focus or cursor.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Optional fuzzy app name filter (case-insensitive)."]
                    ]
                ]
            ],
            [
                "name": "screenshot_window",
                "description": "Capture a window in the background using ScreenCaptureKit without bringing it to the foreground or moving the cursor.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "window_id": ["type": "integer", "description": "Window ID from list_windows."],
                        "app": ["type": "string", "description": "Fuzzy app name if window_id is omitted."],
                        "title": ["type": "string", "description": "Optional fuzzy window title filter when using app."],
                        "max_dimension": ["type": "integer", "description": "Max width or height in pixels (default 1440)."]
                    ]
                ]
            ],
            [
                "name": "click_window",
                "description": "Send a mouse click to a target window without stealing focus. Native apps get CGEvent.postToPid (no cursor movement). Electron/Chromium windows get an AXPress on the element under the point (background, no pointer movement and no app activation), falling back to a system HID click with the pointer restored to its previous position only when the point has no usable AX action and the window is frontmost. Displays a non-blocking virtual cursor animation.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "window_id": ["type": "integer", "description": "Target window ID."],
                        "app": ["type": "string", "description": "Fuzzy app name if window_id is omitted."],
                        "x": ["type": "number", "description": "X coordinate (window-relative if relative=true, else screen coordinate)."],
                        "y": ["type": "number", "description": "Y coordinate (window-relative if relative=true, else screen coordinate)."],
                        "relative": ["type": "boolean", "description": "If true, x/y are relative to the target window's top-left corner (default true)."],
                        "button": ["type": "string", "enum": ["left", "right"], "description": "Mouse button (default left)."],
                        "click_count": ["type": "integer", "description": "1 for single click, 2 for double click (default 1)."],
                        "focus": ["type": "boolean", "description": "Whether to also activate the app window (default false)."],
                        "delivery": ["type": "string", "enum": ["auto", "pid", "hid", "ax"], "description": "auto (default): postToPid for native apps; for Electron/Chromium windows an AXPress on the element under the point (no pointer movement, no focus steal), falling back to a system HID click with the pointer restored. pid: always postToPid. hid: HID click with pointer restore. ax: strict AXPress only (no fallback); single click, background, never moves the pointer or activates the app."]
                    ],
                    "required": ["x", "y"]
                ]
            ],
            [
                "name": "scroll_window",
                "description": "Send a scroll wheel event directly to a target window via CGEventPostToPid without moving the user's physical cursor.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "window_id": ["type": "integer", "description": "Target window ID."],
                        "app": ["type": "string", "description": "Fuzzy app name if window_id is omitted."],
                        "x": ["type": "number", "description": "Optional X coordinate (defaults to window center)."],
                        "y": ["type": "number", "description": "Optional Y coordinate (defaults to window center)."],
                        "relative": ["type": "boolean", "description": "If true, x/y are window-relative (default true)."],
                        "delta_y": ["type": "integer", "description": "Vertical scroll lines (positive = up, negative = down)."],
                        "delta_x": ["type": "integer", "description": "Horizontal scroll lines (default 0)."]
                    ],
                    "required": ["delta_y"]
                ]
            ],
            [
                "name": "type_text",
                "description": "Type Unicode text directly into a target application via CGEventPostToPid without moving the mouse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID (overrides app)."],
                        "text": ["type": "string", "description": "Text to type."]
                    ],
                    "required": ["text"]
                ]
            ],
            [
                "name": "press_key",
                "description": "Send a key or shortcut (e.g. 'Return', 'Escape', 'Down', 'cmd+a', 'cmd+shift+u') directly to a target application via CGEventPostToPid.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID (overrides app)."],
                        "key": ["type": "string", "description": "Key combo string."]
                    ],
                    "required": ["key"]
                ]
            ],
            [
                "name": "get_ui_elements",
                "description": "Inspect Accessibility UI elements of a target app without activating it. Includes safety node limit to avoid timeouts on huge lists.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID."],
                        "role": ["type": "string", "description": "Optional AXRole filter (e.g. AXButton, AXStaticText)."],
                        "title": ["type": "string", "description": "Optional substring filter on title/description/value."],
                        "max_depth": ["type": "integer", "description": "Max traversal depth (default 6, max 10)."],
                        "max_elements": ["type": "integer", "description": "Max matched elements to return (default 80)."]
                    ]
                ]
            ],
            [
                "name": "ax_press",
                "description": "Trigger AXPress directly on a UI element of a target app via Accessibility API without moving the mouse or stealing focus.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID."],
                        "title": ["type": "string", "description": "Substring to match element title/description."],
                        "role": ["type": "string", "description": "Optional AXRole filter (e.g. AXButton, AXMenuItem)."]
                    ],
                    "required": ["title"]
                ]
            ],
            [
                "name": "click_menu",
                "description": "Trigger a menu bar item of a target app via Accessibility API without activating the app (supports localized/Chinese menu names).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID."],
                        "path": ["type": "string", "description": "Menu path separated by ' > ', e.g. '邮箱 > 将所有邮件标记为已读'."]
                    ],
                    "required": ["path"]
                ]
            ],
            [
                "name": "ax_set_value",
                "description": "Set text value directly on an editable Accessibility text field/area via AXValue without requiring keyboard focus or moving the mouse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Target app name (fuzzy match)."],
                        "pid": ["type": "integer", "description": "Target process ID."],
                        "title": ["type": "string", "description": "Optional substring matching field title, description, or placeholder."],
                        "role": ["type": "string", "description": "Optional AXRole filter (defaults to AXTextField/AXTextArea)."],
                        "value": ["type": "string", "description": "Text value to write."]
                    ],
                    "required": ["value"]
                ]
            ],
            [
                "name": "virtual_display_create",
                "description": "Create an isolated software virtual monitor via CGVirtualDisplay so the AI can place and capture windows there without Stage Manager interference or cluttering the main display.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "width": ["type": "integer", "description": "Logical width in pixels (default 1440)."],
                        "height": ["type": "integer", "description": "Logical height in pixels (default 900)."],
                        "hidpi": ["type": "boolean", "description": "Enable HiDPI mode (default false)."]
                    ]
                ]
            ],
            [
                "name": "virtual_display_destroy",
                "description": "Destroy the software virtual monitor created by virtual_display_create.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "move_window",
                "description": "Move a window to specific screen coordinates (or onto the active virtual display when to_virtual_display=true) without focusing it.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "window_id": ["type": "integer", "description": "Target window ID."],
                        "app": ["type": "string", "description": "Fuzzy app name if window_id is omitted."],
                        "x": ["type": "number", "description": "Target screen X coordinate."],
                        "y": ["type": "number", "description": "Target screen Y coordinate."],
                        "to_virtual_display": ["type": "boolean", "description": "If true, places the window at the top-left of the active GhostMac virtual display."]
                    ]
                ]
            ],
            [
                "name": "chrome_list_tabs",
                "description": "List open Google Chrome tabs through the GhostMac Chrome extension without triggering remote debugging prompts.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "chrome_open_tab",
                "description": "Open a URL in Google Chrome through the GhostMac Chrome extension (background and grouped into the blue 'AI' tab group by default).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string", "description": "URL to open."],
                        "active": ["type": "boolean", "description": "Whether to switch focus to the new tab (default false)."],
                        "grouped": ["type": "boolean", "description": "Whether to put the tab into a dedicated Chrome tab group (default true)."],
                        "group_name": ["type": "string", "description": "Custom tab group label (default 'AI')."]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "chrome_close_tab",
                "description": "Close a Chrome tab by tab_id through the GhostMac Chrome extension.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab_id": ["type": "integer", "description": "Chrome tab ID from chrome_list_tabs."]
                    ],
                    "required": ["tab_id"]
                ]
            ],
            [
                "name": "chrome_read_page",
                "description": "Read title, URL, visible text, and interactive elements from a Chrome tab in the background.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab_id": ["type": "integer", "description": "Target tab ID (defaults to active tab)."],
                        "max_chars": ["type": "integer", "description": "Max text characters to return (default 4000)."]
                    ]
                ]
            ],
            [
                "name": "chrome_click",
                "description": "Click an element in a background Chrome tab by CSS selector or visible text without moving the mouse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab_id": ["type": "integer", "description": "Target tab ID (defaults to active tab)."],
                        "selector": ["type": "string", "description": "CSS selector to click."],
                        "text": ["type": "string", "description": "Fallback visible text match if selector is omitted."]
                    ]
                ]
            ],
            [
                "name": "chrome_fill",
                "description": "Fill an input or textarea in a background Chrome tab by CSS selector and dispatch input/change events.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab_id": ["type": "integer", "description": "Target tab ID (defaults to active tab)."],
                        "selector": ["type": "string", "description": "CSS selector of the input/textarea."],
                        "value": ["type": "string", "description": "Text value to fill."]
                    ],
                    "required": ["selector", "value"]
                ]
            ],
            [
                "name": "chrome_eval",
                "description": "Execute JavaScript in a background Chrome tab and return the JSON-serializable result.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab_id": ["type": "integer", "description": "Target tab ID (defaults to active tab)."],
                        "expression": ["type": "string", "description": "JavaScript expression or function body returning a value."]
                    ],
                    "required": ["expression"]
                ]
            ]
        ]
    }
}
