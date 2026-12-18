import CoreGraphics
import Testing
@testable import GhostMacMCP

struct DisplayPlacementTests {
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let lower = CGRect(x: 83, y: 1080, width: 1728, height: 1117)
    let canvas = CGSize(width: 1440, height: 900)

    @Test func bottomDockKeepsItsEdge() throws {
        let layout = DisplayPlacement.Layout(main: 3, frames: [1: lower, 3: main], edge: .bottom)
        let frame = try #require(layout.placing(canvas))
        #expect(frame == CGRect(x: 240, y: -900, width: 1440, height: 900))
        #expect(frame.maxY == main.minY)
        #expect(layout.frames == [1: lower, 3: main])
    }

    @Test func leftAndRightDocksKeepTheirEdges() throws {
        let left = DisplayPlacement.Layout(main: 3, frames: [3: main], edge: .left)
        let right = DisplayPlacement.Layout(main: 3, frames: [3: main], edge: .right)
        #expect(try #require(left.placing(canvas)).minX == main.maxX)
        #expect(try #require(right.placing(canvas)).maxX == main.minX)
        #expect(left.placing(CGSize(width: 1000, height: 1500)) == nil)
    }

    @Test func occupiedEdgesAndOversizedCanvas() throws {
        let top = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        let layout = DisplayPlacement.Layout(main: 3, frames: [3: main, 7: top], edge: .bottom)
        let frame = try #require(layout.placing(canvas))
        #expect(frame.maxY == top.minY)
        #expect(frame.intersection(main).isEmpty && frame.intersection(top).isEmpty)
        #expect(layout.placing(CGSize(width: 2560, height: 1440)) == nil)
        #expect(layout.placing(.zero) == nil)
    }

    @Test func smallMarginsNeverPushWindowsOffTheCanvas() throws {
        let screen = CGRect(origin: CGPoint(x: 240, y: -900), size: canvas)
        let window = CGSize(width: 1410, height: 860)
        let point = try #require(DisplayPlacement.destination(for: window, in: screen))
        #expect(screen.contains(CGRect(origin: point, size: window)))
        #expect(DisplayPlacement.destination(for: CGSize(width: 1441, height: 600), in: screen) == nil)
        #expect(DisplayPlacement.destination(for: CGSize(width: 800, height: 900), in: screen) == nil)
    }
}
