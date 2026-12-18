import AppKit
import CoreGraphics

/// 只移动工作屏。让程序坞所在方向的整条边贴着实体屏，不给它留一条新的外沿。
enum DisplayPlacement {
    typealias ID = CGDirectDisplayID
    enum Edge: String { case bottom, left, right }
    struct Layout: Equatable {
        let main: ID
        let frames: [ID: CGRect]
        let edge: Edge

        func placing(_ size: CGSize) -> CGRect? {
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
            let ordered = frames.keys.sorted { ($0 != main ? $0 : 0) < ($1 != main ? $1 : 0) }
            for id in ordered {
                guard let anchor = frames[id] else { continue }
                let origin: CGPoint
                switch edge {
                case .bottom:
                    guard size.width <= anchor.width else { continue }
                    origin = CGPoint(x: floor(anchor.midX - size.width / 2), y: anchor.minY - size.height)
                case .left, .right:
                    guard size.height <= anchor.height else { continue }
                    let x = edge == .left ? anchor.maxX : anchor.minX - size.width
                    origin = CGPoint(x: x, y: floor(anchor.midY - size.height / 2))
                }
                let frame = CGRect(origin: origin, size: size)
                if frames.values.allSatisfy({ $0.intersection(frame).isEmpty }) { return frame }
            }
            return nil
        }
    }

    static var dockEdge: Edge {
        let value = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")?["orientation"] as? String
        return value.flatMap(Edge.init(rawValue:)) ?? .bottom
    }

    static func isCanvas(_ id: ID) -> Bool {
        id != 0 && id != CGMainDisplayID() && CGDisplayIsBuiltin(id) == 0 &&
            CGDisplayVendorNumber(id) == 0x1234 && CGDisplayModelNumber(id) == 0x5678 && CGDisplaySerialNumber(id) == 1
    }

    static func activeIDs() -> [ID]? {
        var ids = [ID](repeating: 0, count: 128)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count > 0, count < ids.count else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    static func snapshot(excluding excluded: ID? = nil) -> Layout? {
        guard let ids = activeIDs(), ids.contains(CGMainDisplayID()),
              ids.allSatisfy({ CGDisplayIsInMirrorSet($0) == 0 }) else { return nil }
        var frames: [ID: CGRect] = [:]
        for id in ids where id != excluded {
            let frame = CGDisplayBounds(id)
            guard !isCanvas(id), !frame.isEmpty, !frame.isInfinite else { return nil }
            frames[id] = frame
        }
        return Layout(main: CGMainDisplayID(), frames: frames, edge: dockEdge)
    }

    static func place(_ id: ID, relativeTo original: Layout) -> CGRect? {
        guard isCanvas(id), CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
              snapshot(excluding: id) == original,
              let target = original.placing(CGDisplayBounds(id).size),
              let x = Int32(exactly: target.minX), let y = Int32(exactly: target.minY) else { return nil }
        if CGDisplayBounds(id) != target {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let config else { return nil }
            guard CGConfigureDisplayOrigin(config, id, x, y) == .success, !ControlGate.isBlocked else {
                CGCancelDisplayConfiguration(config)
                return nil
            }
            // 完成事务后配置对象即失效，不能再 cancel。默认只在宿主进程存活期间生效。
            guard CGCompleteDisplayConfiguration(config, CGConfigureOption(rawValue: 0)) == .success else { return nil }
        }
        guard CGDisplayBounds(id) == target, snapshot(excluding: id) == original else { return nil }
        return target
    }

    // Dock 的窗口随屏幕迁移。按进程和窗口层判断，不依赖“程序坞”等本地化名称。
    static func dockOnDisplay(_ bounds: CGRect) -> Bool {
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").map(\.processIdentifier)
        let level = CGWindowLevelForKey(.dockWindow)
        guard !owners.isEmpty, let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return true }
        return windows.contains { item in
            guard let pid = item[kCGWindowOwnerPID as String] as? pid_t, owners.contains(pid),
                  item[kCGWindowLayer as String] as? Int32 == level,
                  let data = item[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: data as CFDictionary) else { return false }
            return bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    static func destination(for size: CGSize, in display: CGRect) -> CGPoint? {
        guard size.width > 0, size.height > 0, display.width >= size.width, display.height >= size.height + 40 else { return nil }
        return CGPoint(x: display.minX + min(40, floor((display.width - size.width) / 2)), y: display.minY + 40)
    }

    static func intersectsCanvas(_ bounds: CGRect) -> Bool {
        guard let displays = activeIDs() else { return true }
        return displays.contains { isCanvas($0) && !bounds.intersection(CGDisplayBounds($0)).isEmpty }
    }
}
