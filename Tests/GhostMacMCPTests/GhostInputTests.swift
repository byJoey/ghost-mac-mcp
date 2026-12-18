import Foundation
import AppKit
import Testing
@testable import GhostMacMCP

struct GhostInputTests {
    @Test func keyCombinationsAreStrict() {
        for key in ["Return", "cmd+a", "Command + Shift + U", "alt+ctrl+delete", "option+left", "f12"] {
            #expect(GhostInput.isValidKeyCombo(key))
        }
        for key in ["", "+a", "cmd", "cmd+", "cmd++x", "cmdd+w", "cmd+command+x", "foo+return", "ctrl+f13"] {
            #expect(!GhostInput.isValidKeyCombo(key))
        }
    }

    @Test func unicodeChunksPreserveSurrogatePairs() {
        for length in 0...33 {
            let text = String(repeating: "甲", count: length) + "\u{20000}乙" + String(repeating: "\u{1F4BB}", count: 30)
            let units = Array(text.utf16)
            var start = 0
            var rebuilt = ""
            while start < units.count {
                let end = GhostInput.chunkEnd(units, from: start)
                #expect((1...16).contains(end - start))
                #expect(!(0xD800...0xDBFF).contains(units[end - 1]))
                rebuilt += String(decoding: units[start..<end], as: UTF16.self)
                start = end
            }
            #expect(rebuilt == text)
        }
    }

    @Test func autoNeverRequestsHID() {
        #expect(GhostInput.clickDelivery("auto", chromium: false, clicks: 2, focus: false) == "pid")
        #expect(GhostInput.clickDelivery("auto", chromium: true, clicks: 1, focus: false) == "ax")
        #expect(GhostInput.clickDelivery("auto", chromium: true, clicks: 2, focus: false) == nil)
        #expect(GhostInput.clickDelivery("ax", chromium: false, clicks: 1, focus: true) == nil)
        #expect(GhostInput.clickDelivery("hid", chromium: true, clicks: 3, focus: false) == "hid")
        #expect(GhostInput.clickDelivery("pid", chromium: true, clicks: 0, focus: false) == nil)
        #expect(GhostInput.clickDelivery("invalid", chromium: false, clicks: 1, focus: false) == nil)
    }

    @Test func invalidPointsAndOutsideCoordinatesAreRejected() {
        let frame = CGRect(x: -500, y: -100, width: 500, height: 400)
        #expect(GhostInput.checkedPoint(in: frame, x: 0, y: 0, relative: true) == frame.origin)
        #expect(GhostInput.checkedPoint(in: frame, x: -5, y: 200, relative: false) == CGPoint(x: -5, y: 200))
        for x in [Double.nan, .infinity, -.infinity, -1, 500, 1e40] {
            #expect(GhostInput.checkedPoint(in: frame, x: x, y: 0, relative: true) == nil)
        }
        #expect(GhostInput.checkedPoint(in: frame, x: 20, y: 400, relative: true) == nil)
        #expect(GhostInput.checkedPoint(in: .null, x: 0, y: 0, relative: true) == nil)
        #expect(GhostInput.checkedPoint(in: .infinite, x: 0, y: 0, relative: false) == nil)
    }

    @Test func axSelectorRequiresOneBestCandidate() {
        let labels = [["清除记忆"], ["清除", "清除"], ["删除其他"], ["Delete"]]
        #expect(GhostInput.uniqueMatch(labels, title: "清除") == 1)
        #expect(GhostInput.uniqueMatch(labels, title: "清") == nil)
        #expect(GhostInput.uniqueMatch(labels, title: "dele") == 3)
        #expect(GhostInput.uniqueMatch(labels, title: "dele", allowPartial: false) == nil)
        #expect(GhostInput.uniqueMatch(labels, title: "  ") == nil)
        #expect(GhostInput.uniqueMatch(labels, title: nil) == nil)
        #expect(GhostInput.uniqueMatch([[]], title: nil) == 0)
        #expect(GhostInput.uniqueMatch([["保存"], ["保存"]], title: "保存") == nil)
    }

    @Test func hidRequiresUncoveredFrontWindowAndOwner() {
        let frame = CGRect(x: 10, y: 10, width: 800, height: 600)
        let window = WindowInfo(windowId: 21, pid: 77, appName: "测试", title: "目标", bounds: frame, layer: 0, isOnScreen: true)
        func entry(_ id: CGWindowID, _ owner: pid_t, _ layer: Int, _ bounds: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: bounds.dictionaryRepresentation]
        }
        let target = entry(21, 77, 0, frame)
        let small = CGRect(x: 19, y: 19, width: 5, height: 5)
        let point = CGPoint(x: 20, y: 20)
        func valid(_ list: [[String: Any]], frontPID: pid_t = 77) -> Bool {
            GhostInput.isHIDTarget(window, at: point, frontPID: frontPID, windows: list, overlayPID: 999)
        }
        #expect(valid([target]))
        #expect(!valid([target], frontPID: 78))
        #expect(!valid([entry(22, 77, 0, frame), target]))
        #expect(!valid([entry(22, 77, 0, frame.offsetBy(dx: 1000, dy: 0)), target]))
        #expect(!valid([entry(23, 78, 5, small), target]))
        #expect(!valid([entry(21, 77, 0, frame.offsetBy(dx: 1, dy: 0))]))
        #expect(!valid([entry(21, 78, 0, frame)]))
        #expect(!valid([[:], target]))
        #expect(valid([entry(23, 999, NSWindow.Level.floating.rawValue, small), target]))
    }

    @Test func virtualDisplaySizeMustBeSupported() {
        #expect(VirtualDisplayManager.validSize(width: 800, height: 600))
        #expect(VirtualDisplayManager.validSize(width: 3840, height: 2160))
        #expect(!VirtualDisplayManager.validSize(width: 799, height: 600))
        #expect(!VirtualDisplayManager.validSize(width: 1440, height: 2161))
        #expect(!VirtualDisplayManager.validSize(width: .max, height: .min))
    }
}
