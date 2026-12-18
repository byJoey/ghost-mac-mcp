import Testing
import CryptoKit
import Foundation
import CoreGraphics
@testable import GhostMacMCP

struct ControlTests {
    typealias Object = [String: Any]
    private func window(id: UInt32 = 3, pid: Int32 = 9, name: String = "Test", title: String = "A",
                        bounds: CGRect = CGRect(x: -50, y: 10, width: 800, height: 600)) -> WindowInfo {
        WindowInfo(windowId: id, pid: pid, appName: name, title: title, bounds: bounds, layer: 0, isOnScreen: true)
    }
    private var frame: ComputerActions.Frame {
        ComputerActions.Frame(id: "frame", window: window(), bounds: window().bounds, width: 1600,
                              height: 1200, limit: 1600, timestamp: 100, generation: 1)
    }

    @Test func uiLanguageAndToolNames() {
        #expect(L10n.prefersChinese(override: nil, languages: ["zh-Hans-SG", "en-SG"]))
        #expect(L10n.prefersChinese(override: "zh_CN", languages: ["en-US"]))
        #expect(!L10n.prefersChinese(override: "en", languages: ["zh-Hant-TW"]))
        #expect(!L10n.prefersChinese(override: nil, languages: ["de-DE", "zh"]))
        #expect(L10n.prefersChinese(override: "auto", languages: ["zh-Hant"]))
        let toolNames = Set(MCPServer.toolDefinitions().compactMap { $0["name"] as? String })
        #expect(Set(L10n.actionNames.keys) == toolNames)
    }

    @Test func explicitTargetsNeverFallBack() {
        let windows = [window(), window(id: 4, title: "AB"), window(id: 5, pid: 10, name: "Test Helper")]
        func pick(_ id: Int? = nil, _ app: String? = nil, _ title: String? = nil) -> UInt32? {
            WindowCapture.selectWindow(windows, windowId: id, app: app, title: title)?.windowId
        }
        #expect(pick() == nil)
        #expect(pick(nil, " ") == nil)
        #expect(pick(nil, nil, "A") == nil)
        #expect(pick(nil, "Test") == nil)
        #expect(pick(nil, "Test", "A") == 3)
        #expect(pick(nil, "Test", "missing") == nil)
        #expect(pick(3, "Other") == nil)
        #expect(pick(4, "Test", "missing") == nil)
        #expect(pick(5, "Test") == nil)
        #expect(pick(3) == 3)
        #expect(pick(5, "test helper") == 5)
        #expect(pick(42) == nil)
    }

    @Test func oldAndPausedCommandsDoNotRunAfterResume() {
        let previous = ControlGate.snapshot()
        #expect(!previous.paused)
        let paused = ControlGate.toggle()
        let during = ControlGate.snapshot()
        let resumed = ControlGate.toggle()
        #expect(paused && !resumed)
        #expect(ControlGate.run(previous) { ControlGate.isBlocked })
        #expect(ControlGate.run(during) { ControlGate.isBlocked })
        #expect(!ControlGate.run(ControlGate.snapshot()) { ControlGate.isBlocked })
        #expect(!ControlGate.isBlocked)
    }

    @Test func staleCaptureOrReusedWindowRejected() throws {
        #expect(frame.matches(window(), now: 200))
        #expect(!frame.matches(window(), now: 221))
        #expect(!frame.matches(window(pid: 42), now: 200))
        #expect(!frame.matches(window(id: 88), now: 200))
        #expect(!frame.matches(window(bounds: frame.bounds.offsetBy(dx: 2, dy: 1)), now: 200))
        #expect(!frame.matches(window(bounds: frame.bounds.insetBy(dx: 1, dy: 0)), now: 200))
        #expect(try frame.relativePoint(["x": 512, "y": 300]) == CGPoint(x: 256, y: 150))
        for x: Any in [false, 1600, -1, "1", Double.infinity, Double.nan] as [Any] {
            #expect(throws: ComputerActions.Problem.self) { try frame.relativePoint(["x": x, "y": 0]) }
        }
    }

    @Test func batchChecksAllStepsBeforeInput() throws {
        let click: Object = ["type": "click", "x": 23, "y": 50]
        let valid: [Object] = [click, ["type": "keypress", "keys": ["cmd", "a"]], ["type": "type", "text": "测试"],
                               ["type": "scroll", "x": 120, "y": 80, "scroll_x": 0, "scroll_y": 220],
                               ["type": "drag", "path": [["x": 4, "y": 6], ["x": 7, "y": 20]]],
                               ["type": "wait"], ["type": "screenshot"]]
        #expect(MCPServer.validationError(name: "computer_actions", args: ["capture_id": "demo", "actions": valid]) == nil)
        #expect(try ComputerActions.plan(valid, frame: frame, chromium: false).count == valid.count)
        #expect(throws: ComputerActions.Problem.self) { try ComputerActions.plan(valid, frame: frame, chromium: true) }
        let invalid: [Object] = [
            ["type": "keypress", "keys": ["cmm", "x"]], ["type": "wait", "ms": true],
            ["type": "wait", "ms": 2001], ["type": "type", "text": ""], ["type": "move", "x": 1, "y": 1200],
            ["type": "click", "x": 1, "y": 1, "delivery": "hid"], ["type": "drag", "path": [["x": 1, "y": 1]]],
            ["type": "scroll", "x": 10, "y": 20, "scroll_x": 0.5, "scroll_y": 2],
            ["type": "type", "text": String(repeating: "𠀀", count: 1025)], ["type": "unknown"]
        ]
        for bad in invalid {
            #expect(throws: ComputerActions.Problem.self) { try ComputerActions.plan([click, bad], frame: frame, chromium: false) }
        }
        let tooLong: [Object] = Array(repeating: ["type": "wait", "ms": 1800], count: 3)
        for batch in [valid + [click], Array(repeating: click, count: 13), tooLong, []] {
            #expect(throws: ComputerActions.Problem.self) { try ComputerActions.plan(batch, frame: frame, chromium: false) }
        }
    }

    @Test func routedEventsCarryWindowAndLocalCoordinates() throws {
        let target = window()
        #expect(GhostInput.canRoutePointer)
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                        mouseCursorPosition: CGPoint(x: 50, y: 70), mouseButton: .left))
        GhostInput.tagEvent(event, window: target)
        let field = try #require(CGEventField(rawValue: 51))
        #expect(event.getIntegerValueField(field) == 3)
        #expect(event.getIntegerValueField(.mouseEventWindowUnderMousePointer) == 3)
        #expect(event.getIntegerValueField(.eventTargetUnixProcessID) == 9)
        #expect(event.location == CGPoint(x: 50, y: 70))
    }

    @Test func nativeHostOnlyAllowsBundledExtension() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appendingPathComponent("chrome-extension/manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        let key = try #require(manifest["key"] as? String)
        let bytes = try #require(Data(base64Encoded: key))
        let alphabet = Array("abcdefghijklmnop")
        let id = String(SHA256.hash(data: bytes).prefix(16).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] })
        let file = ChromeBridge.manifest(executable: URL(fileURLWithPath: "/example"))
        #expect(file["allowed_origins"] as? [String] == ["chrome-extension://\(id)/"])
        #expect(manifest["version"] as? String == "1.0.0")
        #expect(!ChromeBridge.trustedChrome())
    }

    @Test func nativePipeFramingAndFailureBounds() throws {
        let pipe = Pipe()
        let input = pipe.fileHandleForReading.fileDescriptor, output = pipe.fileHandleForWriting.fileDescriptor
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        try ChromeBridge.writeMessage(["value": "测试\n\u{20000}"], to: output, until: deadline)
        let decoded = try ChromeBridge.readMessage(input, until: deadline)
        #expect(decoded["value"] as? String == "测试\n\u{20000}")
        for length in [0, UInt32(ChromeBridge.messageLimit) + 1] {
            try pipe.fileHandleForWriting.write(contentsOf: withUnsafeBytes(of: length) { Data($0) })
            #expect(throws: ChromeBridge.BridgeError.self) { try ChromeBridge.readMessage(input, until: deadline) }
        }
        #expect(throws: ChromeBridge.BridgeError.self) { try ChromeBridge.readMessage(input, until: 0) }
        #expect(throws: ChromeBridge.BridgeError.self) {
            try ChromeBridge.writeMessage(["data": String(repeating: "a", count: ChromeBridge.messageLimit)], to: output, until: deadline)
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data([2, 0, 0, 0, 123]))
        try pipe.fileHandleForWriting.close()
        #expect(throws: ChromeBridge.BridgeError.self) { try ChromeBridge.readMessage(input, until: deadline) }
    }
}
