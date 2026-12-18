import Testing
@testable import GhostMacMCP

struct ChromeTaskTests {
    @Test func taskIsLocalToTheConnectionAndOnlyAffectsNewTabs() {
        var first = ChromeTask()
        let second = ChromeTask()
        let url = ["url": "https://example.test"]
        #expect(first.id != second.id)
        #expect(first.opening(url)["group_name"] == nil)
        first.start("核对报价")
        let initial = first.id
        #expect(first.opening(url)["group_name"] as? String == "核对报价")
        #expect(first.opening(["url": "https://shop.test"])["session_id"] as? String == initial)
        #expect(first.opening(["group_name": "运费"])["group_name"] as? String == "运费")
        #expect(first.opening(["group_name": "AI"])["group_name"] as? String == "核对报价")
        #expect(first.opening(["grouped": false, "group_name": "运费"])["group_name"] == nil)
        #expect(first.name == "核对报价")
        #expect(second.name == nil)
        first.start("核对报价")
        #expect(first.id != initial)
        first.start(nil)
        #expect(first.opening(url)["group_name"] == nil)
    }

    @Test func nameIsShortAndTheSessionIdIsNotACallerArgument() {
        #expect(ChromeTask.title(" 对比  东京机票 ") == "对比 东京机票")
        #expect(ChromeTask.title("AI") == nil)
        #expect(ChromeTask.title("AI 服务器选型") == "AI 服务器选型")
        #expect(ChromeTask.title("对比\u{202E}费用") == nil)
        #expect(ChromeTask.title(String(repeating: "组", count: 49)) == nil)
        #expect(MCPServer.validationError(name: "chrome_name_session", args: [:]) == nil)
        #expect(MCPServer.validationError(name: "chrome_name_session", args: ["name": "查机票"]) == nil)
        #expect(MCPServer.validationError(name: "chrome_name_session", args: ["name": "  "]) != nil)
        #expect(MCPServer.validationError(name: "chrome_name_session", args: ["name": "ai"]) != nil)
        #expect(MCPServer.validationError(name: "chrome_open_tab", args: ["url": "https://example.test/", "session_id": "other"]) != nil)
    }
}
