import CoreGraphics
import Testing
@testable import GhostMacMCP

struct WindowBadgeTests {
    @Test func labelsReflectTheCurrentAction() {
        #expect(WindowBadge.title(for: "screenshot_window", chinese: true) == "截取窗口")
        #expect(WindowBadge.title(for: "chrome_fill", chinese: true) == "填写表单")
        #expect(WindowBadge.title(for: "type_text", chinese: true) == "输入文字")
        #expect(WindowBadge.title(for: "computer_actions", chinese: true) == "连续操作")
        #expect(WindowBadge.title(for: "chrome_fill", chinese: false) == "Fill form")
        for action in L10n.actionNames.keys {
            #expect(WindowBadge.title(for: action, chinese: false) != "Working")
            #expect(WindowBadge.title(for: action, chinese: true) != "操作中")
        }
        #expect(WindowBadge.title(for: "未知内容", chinese: true) == "操作中")
        #expect(WindowBadge.title(for: "unrecognized", chinese: false) == "Working")
    }

    @Test func changingLabelsKeepsTheRightEdgeFixed() {
        let bounds = CGRect(x: -840, y: -900, width: 800, height: 600)
        let short = WindowBadge.frame(in: bounds, preferredWidth: 56, primaryHeight: 1080)
        let long = WindowBadge.frame(in: bounds, preferredWidth: 107.2, primaryHeight: 1080)
        #expect(short.width == 60)
        #expect(long.width == 108)
        #expect(long.maxX == short.maxX)
        #expect(long.maxX == bounds.maxX - 12)
        #expect(long.maxY == 1080 - bounds.minY - 8)
    }

    @Test func smallWindowClampsWidthAndReleasesItWhenResized() {
        let small = CGRect(x: 200, y: 150, width: 100, height: 60)
        let limited = WindowBadge.frame(in: small, preferredWidth: 120, primaryHeight: 1080)
        #expect(limited.minX >= small.minX)
        #expect(limited.maxX == small.maxX - 12)
        let enlarged = CGRect(x: 200, y: 150, width: 500, height: 300)
        let full = WindowBadge.frame(in: enlarged, preferredWidth: 120, primaryHeight: 1080)
        #expect(full.width == 120)
        #expect(full.maxX == enlarged.maxX - 12)
    }
}
