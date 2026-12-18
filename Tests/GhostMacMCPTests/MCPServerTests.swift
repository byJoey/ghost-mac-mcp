import Foundation
import Testing
@testable import GhostMacMCP

@Suite(.serialized)
struct MCPServerTests {
    private typealias Object = [String: Any]
    private typealias Executor = (String, Object) -> MCPToolResult

    private func request(_ id: Int, _ name: String, _ args: Any) throws -> Data {
        let object: Object = ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": name, "arguments": args]]
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(0x0A)
        return line
    }

    private func exchange(_ chunks: [Data], allowEval: Bool = false,
                          executor: @escaping Executor = { _, _ in Issue.record("Unexpected tool execution"); return .text("") }) throws -> [Object] {
        var input = chunks.makeIterator()
        var output: [Data] = []
        let server = MCPServer(toolExecutor: executor, allowEval: allowEval, write: { output.append($0) })
        server.serve { input.next() }
        return try output.map { line in
            #expect(line.last == 0x0A)
            #expect(!line.dropLast().contains(0x0A))
            return try #require(try JSONSerialization.jsonObject(with: line) as? Object)
        }
    }

    private func errorCode(_ response: Object) -> Int? {
        (response["error"] as? Object)?["code"] as? Int
    }

    @Test func testVersionNegotiationNotificationsAndList() throws {
        let input = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"unsupported"}}
        {"jsonrpc":"2.0","method":"tools/call","params":{"name":"virtual_display_destroy"}}
        {"jsonrpc":"2.0","id":"list","method":"tools/list"}
        """
        let replies = try exchange([Data(input.utf8)])
        try #require(replies.count == 3)
        let results = try replies.map { try #require($0["result"] as? Object) }
        #expect(results[0]["protocolVersion"] as? String == "2024-11-05")
        #expect(results[1]["protocolVersion"] as? String == "2025-11-25")
        #expect((results[1]["serverInfo"] as? Object)?["version"] as? String == "1.1.0")
        #expect(replies[2]["id"] as? String == "list")
        let tools = try #require(results[2]["tools"] as? [Object])
        #expect(Set(tools.compactMap { $0["name"] as? String }).count == 24)
        #expect(tools.last?["name"] as? String == "computer_actions")
        for tool in tools.dropLast() {
            let schema = try #require(tool["inputSchema"] as? Object)
            #expect(schema["additionalProperties"] as? Bool == false)
        }
    }

    @Test func toolDescriptionsFollowLanguageWithoutChangingTheProtocol() throws {
        func inspect(_ value: Any, chinese: Bool, expectsDescription: Bool = false) throws -> Any {
            if var object = value as? Object {
                if expectsDescription {
                    let description = try #require(object["description"] as? String)
                    #expect(!description.isEmpty)
                    #expect(description.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } == chinese)
                }
                object.removeValue(forKey: "description")
                if let fields = object.removeValue(forKey: "properties") as? Object {
                    object = try object.mapValues { try inspect($0, chinese: chinese) }
                    object["properties"] = try fields.mapValues { try inspect($0, chinese: chinese, expectsDescription: true) }
                    return object
                }
                return try object.mapValues { try inspect($0, chinese: chinese) }
            }
            if let array = value as? [Any] { return try array.map { try inspect($0, chinese: chinese) } }
            return value
        }
        func protocolData(chinese: Bool) throws -> Data {
            let tools = MCPServer.toolDefinitions(chinese: chinese)
            #expect(tools.count == 24)
            let schemas = try tools.map { try inspect($0, chinese: chinese, expectsDescription: true) }
            return try JSONSerialization.data(withJSONObject: schemas, options: [.sortedKeys])
        }
        let zh = try protocolData(chinese: true)
        let en = try protocolData(chinese: false)
        #expect(zh == en)
        let automatic = MCPServer.toolDefinitions().compactMap { $0["description"] as? String }
        #expect(automatic == MCPServer.toolDefinitions(chinese: L10n.chinese).compactMap { $0["description"] as? String })
    }

    @Test func validationMessagesKeepParameterNamesInBothLanguages() throws {
        let request = try request(1, "chrome_close_tab", [:])
        let response = try exchange([request])
        let error = try #require(response.first?["error"] as? Object)
        #expect(error["code"] as? Int == -32602)
        #expect(error["message"] as? String == (L10n.chinese ? "缺少必填参数 tab_id。" : "Missing required argument: tab_id."))
    }

    @Test func testMalformedFramesRecoverWithoutExecutingTools() throws {
        let input = """
        {
        []
        {"method":"tools/call","id":2}
        {"jsonrpc":"2.0","method":"ping","id":true}
        {"jsonrpc":"2.0","method":"ping","id":null}
        {"jsonrpc":"2.0","method":"ping","id":1.5}
        {"jsonrpc":"2.0","method":"unknown","id":3}
        {"jsonrpc":"2.0","method":"tools/call","id":4,"params":[]}
        {"jsonrpc":"2.0","method":"tools/call","id":5,"params":{"name":"virtual_display_destroy","arguments":[]}}
        {"jsonrpc":"2.0","method":"tools/call","id":6,"params":{"name":"no_such_tool"}}
        {"jsonrpc":"2.0","method":"tools/call","id":7,"params":{"name":"virtual_display_destroy","argument":{}}}
        {"jsonrpc":"2.0","method":"tools/call","id":8,"params":{"name":"type_text","arguments":{"pid":1.0000000000000000001,"text":"a"}}}
        {"jsonrpc":"2.0","method":"ping","id":9}
        """
        let replies = try exchange([Data(input.utf8)])
        #expect(replies.compactMap(errorCode) == [-32700, -32600, -32600, -32600, -32600, -32600, -32601, -32602, -32602, -32602, -32602, -32602])
        #expect(replies.first?["id"] is NSNull)
        #expect(replies.last?["id"] as? Int == 9)
        #expect(replies.last?["result"] != nil)
    }

    @Test func testBoundedFramingUnicodeAndEOF() throws {
        let full = Data(repeating: 65, count: MCPServer.maxRequestBytes)
        let text = "航班\nA𠀀"
        let valid = try request(9, "type_text", ["app": "TextEdit", "text": text])
        let parts = [full, Data("too long".utf8), Data("more\r\n\r\n".utf8)] + valid.dropLast().map { Data([$0]) }
        let responses = try exchange(parts) { name, args in
            #expect(name == "type_text")
            #expect(args["text"] as? String == text)
            return .text(text)
        }
        #expect(responses.compactMap(errorCode) == [-32700])
        let result = try #require(responses.last?["result"] as? Object)
        #expect((result["content"] as? [Object])?.first?["text"] as? String == text)
    }

    @Test func testInvalidArgumentsNeverReachExecutor() throws {
        let invalid: [(String, Object)] = [
            ("list_windows", ["app": "\t\n"]), ("check_permissions", ["extra": 1]),
            ("screenshot_window", [:]), ("screenshot_window", ["window_id": UInt64(UInt32.max) + 1]),
            ("click_window", ["window_id": true, "x": 4, "y": 1]),
            ("click_window", ["window_id": 1, "x": 4, "y": false]),
            ("click_window", ["app": "A", "x": 4, "y": 1, "focus": 1]),
            ("click_window", ["app": "A", "x": 4, "y": 1, "button": "middle"]),
            ("click_window", ["app": "A", "x": 4, "y": 1, "delivery": "ax", "click_count": 2]),
            ("click_window", ["app": "A", "x": 4, "y": 1, "delivery": "ax", "focus": true]),
            ("scroll_window", ["app": "A", "delta_y": 1, "x": 1]),
            ("scroll_window", ["app": "A", "delta_y": 2_147_483_648]),
            ("scroll_window", ["app": "A", "delta_y": 2.5]),
            ("type_text", ["pid": 12, "text": String(repeating: "𠀀", count: 2049)]),
            ("type_text", ["window_id": 1, "text": "test"]), ("press_key", ["pid": -1, "key": "cmd+a"]),
            ("get_ui_elements", ["pid": 2_147_483_648]), ("get_ui_elements", ["pid": 12, "max_depth": 25]),
            ("ax_set_value", ["app": "A", "value": NSNull()]), ("ax_press", ["app": "A", "title": "   "]),
            ("click_menu", ["pid": 12, "path": "View >  > Zoom"]), ("virtual_display_create", ["width": 0]),
            ("move_window", ["app": "A", "x": 1e100, "y": 0]), ("move_window", ["app": "A", "x": 1]),
            ("move_window", ["app": "A", "x": 1, "y": 1, "to_virtual_display": true]),
            ("chrome_open_tab", ["url": "file:///tmp/a"]), ("chrome_open_tab", ["url": "https:example.com"]),
            ("chrome_close_tab", ["tab_id": 0]), ("chrome_read_page", ["max_chars": 50_001]),
            ("chrome_read_page", ["tab_id": "1"]), ("chrome_click", ["tab_id": 1]),
            ("chrome_click", ["tab_id": 1, "selector": "input", "text": "a"]),
            ("chrome_fill", ["selector": "input", "value": "a"]), ("chrome_eval", ["expression": "1"])
        ]
        let requests = try invalid.enumerated().map { try request($0.offset, $0.element.0, $0.element.1) }
        let responses = try exchange(requests)
        #expect(responses.count == invalid.count)
        #expect(responses.compactMap(errorCode) == Array(repeating: -32602, count: invalid.count))
        #expect(MCPServer.validationError(name: "move_window", args: ["app": "A", "x": Double.infinity, "y": 0]) != nil)
    }

    @Test func testAcceptedArgumentsCoverEveryLegacyTool() {
        let valid: [(String, Object)] = [
            ("check_permissions", [:]), ("list_windows", [:]), ("screenshot_window", ["app": "A"]),
            ("click_window", ["app": "A", "relative": false, "x": -1.5, "y": 12, "delivery": "pid"]),
            ("scroll_window", ["window_id": UInt32.max, "delta_y": Int32.min]),
            ("type_text", ["pid": 42, "window_id": 3, "text": " "]), ("press_key", ["app": "A", "window_id": 3, "key": "cmd+a"]),
            ("get_ui_elements", ["pid": 42, "max_depth": 24]), ("ax_press", ["app": "A", "title": "OK"]),
            ("ax_set_value", ["pid": 42, "value": ""]), ("click_menu", ["app": "A", "path": "View > Zoom"]),
            ("virtual_display_create", ["hidpi": true]), ("virtual_display_destroy", [:]),
            ("move_window", ["window_id": 1, "to_virtual_display": true]), ("chrome_list_tabs", [:]),
            ("chrome_open_tab", ["url": "https://example.com/"]), ("chrome_close_tab", ["tab_id": 12]),
            ("chrome_read_page", ["max_chars": 50_000]), ("chrome_click", ["tab_id": 1, "selector": "button"]),
            ("chrome_fill", ["tab_id": 1, "selector": "input", "value": ""]), ("chrome_eval", ["tab_id": 1, "expression": "1"])
        ]
        for (name, args) in valid {
            #expect(MCPServer.validationError(name: name, args: args) == nil, "\(name)")
        }
    }

    @Test func uploadRequiresAnExplicitDocumentAndLocalFiles() throws {
        let args: Object = ["tab_id": 7, "document_id": "doc", "selector": "#attachment", "paths": ["/tmp/图片.png"]]
        #expect(MCPServer.validationError(name: "chrome_upload", args: args) == nil)
        for key in args.keys {
            var invalid = args
            invalid[key] = nil
            #expect(MCPServer.validationError(name: "chrome_upload", args: invalid) != nil)
        }
        for value: Any in [[], ["./note"], ["/tmp/a", 3], ["/tmp/a\0b"], Array(repeating: "/a", count: 17)] as [Any] {
            var invalid = args
            invalid["paths"] = value
            #expect(MCPServer.validationError(name: "chrome_upload", args: invalid) != nil)
        }
    }

    @Test func cancellingAnActiveUploadStopsBeforeTheNextPacket() throws {
        let active = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let upload = try request(1, "chrome_upload", ["tab_id": 7, "document_id": "doc", "selector": "#attachment", "paths": ["/a"]])
        let cancel = Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#.utf8) + Data([10])
        let server = MCPServer(toolExecutor: { _, _ in
            active.signal()
            #expect(resume.wait(timeout: .now() + 5) == .success)
            #expect(ControlGate.isBlocked)
            return .text("cancelled")
        }, write: { _ in Issue.record("取消的调用不应再收到结果") })
        var step = 0
        server.serve {
            step += 1
            if step == 1 { return upload }
            if step == 2 {
                #expect(active.wait(timeout: .now() + 5) == .success)
                return cancel
            }
            resume.signal()
            return nil
        }
    }

    @Test func testEvalRequiresOptIn() throws {
        let input = try request(1, "chrome_eval", ["tab_id": 1, "expression": "1"])
        let denied = try exchange([input])
        #expect((denied.first?["result"] as? Object)?["isError"] as? Bool == true)
        let allowed = try exchange([input], allowEval: true) { _, _ in .text("1") }
        #expect((allowed.first?["result"] as? Object)?["isError"] as? Bool == false)
    }

    @Test func testQueuedCancellationAndDuplicateID() throws {
        let release = DispatchSemaphore(value: 0)
        let input = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_windows"}}
        {"jsonrpc":"2.0","id":"1","method":"tools/call","params":{"name":"virtual_display_destroy"}}
        {"jsonrpc":"2.0","id":"1","method":"tools/call","params":{"name":"virtual_display_destroy"}}
        {"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"1"}}
        {"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":true}}
        {"jsonrpc":"2.0","id":2,"method":"ping"}
        """
        var chunks = [Data(input.utf8)].makeIterator()
        var responses: [Object] = []
        let server = MCPServer(toolExecutor: { name, _ in
            #expect(name == "list_windows")
            #expect(release.wait(timeout: .now() + 5) == .success)
            return .text("ok")
        }, write: { line in
            let response = try #require(try JSONSerialization.jsonObject(with: line) as? Object)
            responses.append(response)
            if response["id"] as? Int == 2 { release.signal() }
        })
        server.serve { chunks.next() }
        #expect(responses.compactMap(errorCode) == [-32600])
        #expect(responses.compactMap { $0["id"] as? Int } == [2, 1])
        #expect(responses.count == 3)
    }

    @Test func testQueueBoundOrderingAndDrain() throws {
        // 用 ping 的回包释放第一个工具，避免靠 sleep 猜测第 17 个请求何时入队。
        let release = DispatchSemaphore(value: 0)
        let calls = try (1...17).map { try request($0, "chrome_close_tab", ["tab_id": $0]) }
        let ping = Data(#"{"jsonrpc":"2.0","method":"ping","id":18}"#.utf8)
        var chunks = (calls + [ping]).makeIterator()
        var ids: [Int] = []
        var errors: [Int] = []
        let server = MCPServer(toolExecutor: { _, args in
            if args["tab_id"] as? Int == 1 { #expect(release.wait(timeout: .now() + 5) == .success) }
            return .text("ok")
        }, write: { line in
            let response = try #require(try JSONSerialization.jsonObject(with: line) as? Object)
            let id = try #require(response["id"] as? Int)
            ids.append(id)
            if let code = self.errorCode(response) { errors.append(code) }
            if id == 18 { release.signal() }
        })
        server.serve { chunks.next() }
        #expect(ids == [17, 18] + Array(1...16))
        #expect(errors == [-32000])
    }
}
