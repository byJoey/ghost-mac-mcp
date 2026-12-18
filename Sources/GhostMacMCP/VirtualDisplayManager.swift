import Foundation
import CoreGraphics
import ObjectiveC.runtime

final class VirtualDisplayManager {
    static let shared = VirtualDisplayManager()

    private let lock = NSLock()
    private var displayObject: AnyObject?
    private var currentDisplayID: CGDirectDisplayID = 0
    private var currentSize: CGSize = .zero
    private var currentHiDPI = false

    var isActive: Bool { lock.withLock { activeBounds() != nil } }
    var info: [String: Any] { lock.withLock { unlockedInfo() } }

    private static func failure(_ code: Int, _ english: String, _ chinese: String) -> NSError {
        NSError(domain: "GhostMac", code: code, userInfo: [NSLocalizedDescriptionKey: L10n.text(english, chinese)])
    }

    private static var interrupted: NSError { failure(409, "Display operation paused or cancelled.", "副屏操作已暂停或取消。") }

    static func validSize(width: Int, height: Int) -> Bool {
        (800...3840).contains(width) && (600...2160).contains(height)
    }

    // 仅在 WindowServer 已将副屏注册为独立的活动显示器时才允许移窗。
    private static func activeBounds(for id: CGDirectDisplayID) -> CGRect? {
        guard id != 0, id != CGMainDisplayID(), CGDisplayIsOnline(id) != 0,
              CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0 else { return nil }
        let bounds = CGDisplayBounds(id)
        guard !bounds.isEmpty, [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy({
            $0.isFinite && $0 >= CGFloat(Int32.min) && $0 <= CGFloat(Int32.max)
        }) else { return nil }
        return bounds
    }

    private func activeBounds() -> CGRect? {
        displayObject == nil ? nil : Self.activeBounds(for: currentDisplayID)
    }

    func create(width: Int = 1440, height: Int = 900, hiDPI: Bool = false) -> Result<[String: Any], Error> {
        lock.lock(); defer { lock.unlock() }
        guard !ControlGate.isBlocked else { return .failure(Self.interrupted) }
        guard Self.validSize(width: width, height: height) else {
            return .failure(Self.failure(400, "Display width must be 800–3840 and height must be 600–2160.", "副屏宽度须在 800 到 3840 之间，高度须在 600 到 2160 之间。"))
        }
        let requestedSize = CGSize(width: width, height: height)
        if displayObject != nil {
            guard let bounds = activeBounds(), currentSize == requestedSize, hiDPI == currentHiDPI else {
                return .failure(Self.failure(409, "Destroy the existing display before recreating it.", "请先移除现有副屏，再重新创建。"))
            }
            return .success(unlockedInfo(bounds: bounds))
        }

        guard let original = DisplayPlacement.snapshot() else {
            return .failure(Self.failure(409, "Another GhostMac display or a mirrored display is active. No display was added.", "已有 GhostMac 虚拟副屏或正在使用镜像显示，未添加新副屏。"))
        }
        guard original.placing(requestedSize) != nil else {
            return .failure(Self.failure(409, "No free edge can fit this display without exposing a new Dock edge. Try a smaller size.", "没有位置能放下这块副屏又不影响程序坞。请缩小副屏尺寸。"))
        }

        let alloc = NSSelectorFromString("alloc")
        let initDisplay = NSSelectorFromString("initWithDescriptor:")
        let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let apply = NSSelectorFromString("applySettings:")
        guard let descCls = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let settingsCls = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeCls = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type,
              let dispCls = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let allocDisplayMethod = class_getClassMethod(dispCls, alloc),
              let allocModeMethod = class_getClassMethod(modeCls, alloc),
              let initDisplayMethod = class_getInstanceMethod(dispCls, initDisplay),
              let initModeMethod = class_getInstanceMethod(modeCls, initMode),
              let applyMethod = class_getInstanceMethod(dispCls, apply),
              class_getInstanceMethod(dispCls, NSSelectorFromString("displayID")) != nil,
              method_getNumberOfArguments(initDisplayMethod) == 3,
              method_getNumberOfArguments(initModeMethod) == 5,
              method_getNumberOfArguments(applyMethod) == 3 else {
            return .failure(Self.failure(501, "CGVirtualDisplay is not supported on this version of macOS.", "当前 macOS 版本不支持 CGVirtualDisplay。"))
        }

        let desc = descCls.init()
        let settings = settingsCls.init()
        // KVC 遇到不存在的私有键会抛出 Objective-C 异常，必须在创建显示器前检查。
        let setters = ["setName:", "setMaxPixelsWide:", "setMaxPixelsHigh:", "setSizeInMillimeters:",
                       "setVendorID:", "setProductID:", "setSerialNum:", "setQueue:"]
        guard setters.allSatisfy({ desc.responds(to: NSSelectorFromString($0)) }),
              settings.responds(to: NSSelectorFromString("setHiDPI:")),
              settings.responds(to: NSSelectorFromString("setModes:")) else {
            return .failure(Self.failure(501, "CGVirtualDisplay configuration keys are not available.", "当前系统缺少 CGVirtualDisplay 所需的配置项。"))
        }
        let w = UInt32(width)
        let h = UInt32(height)
        desc.setValue(L10n.text("GhostMac AI Display", "GhostMac 虚拟副屏"), forKey: "name")
        desc.setValue(NSNumber(value: hiDPI ? w * 2 : w), forKey: "maxPixelsWide")
        desc.setValue(NSNumber(value: hiDPI ? h * 2 : h), forKey: "maxPixelsHigh")
        desc.setValue(NSValue(size: NSSize(width: 400, height: 250)), forKey: "sizeInMillimeters")
        desc.setValue(NSNumber(value: UInt32(0x1234)), forKey: "vendorID")
        desc.setValue(NSNumber(value: UInt32(0x5678)), forKey: "productID")
        desc.setValue(NSNumber(value: UInt32(0x0001)), forKey: "serialNum")
        desc.setValue(DispatchQueue.main, forKey: "queue")

        // 通过 IMP 调用时编译器不知道 alloc/init 的所有权约定；只接管一次 init 返回的 +1。
        typealias RawObject = Unmanaged<AnyObject>
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> RawObject?
        typealias InitModeFn = @convention(c) (RawObject, Selector, UInt32, UInt32, Double) -> RawObject?
        typealias InitDisplayFn = @convention(c) (RawObject, Selector, AnyObject) -> RawObject?
        typealias ApplyFn = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
        let allocMode = unsafeBitCast(method_getImplementation(allocModeMethod), to: AllocFn.self)
        let makeMode = unsafeBitCast(method_getImplementation(initModeMethod), to: InitModeFn.self)
        guard let rawMode = allocMode(modeCls, alloc),
              let mode = makeMode(rawMode, initMode, w, h, 60.0)?.takeRetainedValue() else {
            return .failure(Self.failure(500, "Cannot initialize CGVirtualDisplayMode.", "无法初始化虚拟显示模式 CGVirtualDisplayMode。"))
        }
        settings.setValue(NSNumber(value: hiDPI ? 1 : 0), forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")

        let allocDisplay = unsafeBitCast(method_getImplementation(allocDisplayMethod), to: AllocFn.self)
        let makeDisplay = unsafeBitCast(method_getImplementation(initDisplayMethod), to: InitDisplayFn.self)
        let applySettings = unsafeBitCast(method_getImplementation(applyMethod), to: ApplyFn.self)
        guard !ControlGate.isBlocked else { return .failure(Self.interrupted) }
        guard let rawDisplay = allocDisplay(dispCls, alloc),
              let display = makeDisplay(rawDisplay, initDisplay, desc)?.takeRetainedValue() else {
            return .failure(Self.failure(500, "Cannot initialize CGVirtualDisplay.", "无法初始化虚拟显示器 CGVirtualDisplay。"))
        }
        guard !ControlGate.isBlocked else { return .failure(Self.interrupted) }
        guard applySettings(display, apply, settings).boolValue,
              let id = (display.value(forKey: "displayID") as? NSNumber)?.uint32Value, id != 0 else {
            return .failure(Self.failure(500, "Virtual display configuration failed.", "虚拟副屏配置失败。"))
        }
        let deadline = DispatchTime.now() + 2.0
        repeat {
            guard !ControlGate.isBlocked else { return .failure(Self.interrupted) }
            if Self.activeBounds(for: id) != nil {
                guard let bounds = DisplayPlacement.place(id, relativeTo: original) else {
                    return .failure(Self.failure(409, "Could not place the virtual display without changing the desktop layout.", "无法在保留现有屏幕布局的情况下放置虚拟副屏。"))
                }
                // WindowServer 先发屏幕变更，Dock 稍后才更新。等它就位再把副屏交给调用方。
                var stable = 0
                repeat {
                    guard !ControlGate.isBlocked else { return .failure(Self.interrupted) }
                    Thread.sleep(forTimeInterval: 0.08)
                    if Self.activeBounds(for: id) == bounds, DisplayPlacement.snapshot(excluding: id) == original,
                       !DisplayPlacement.dockOnDisplay(bounds) {
                        stable += 1
                    } else { stable = 0 }
                } while stable < 4 && .now() < deadline
                guard stable == 4, !ControlGate.isBlocked else {
                    return .failure(Self.failure(409, "The virtual display did not settle with the Dock on the desktop. No display kept.", "无法确认虚拟副屏已就绪且未占用程序坞，已取消创建。"))
                }
                displayObject = display
                currentDisplayID = id
                currentSize = requestedSize
                currentHiDPI = hiDPI
                StatusBarController.shared.syncVirtualDisplayMenuState(active: true)
                return .success(unlockedInfo(bounds: bounds))
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while .now() < deadline
        return .failure(Self.failure(504, "WindowServer did not register an independent virtual display.", "WindowServer 未将虚拟副屏注册为独立显示器。"))
    }

    func moveHere(_ window: WindowInfo) -> Result<[String: Any], Error> {
        lock.lock(); defer { lock.unlock() }
        guard let bounds = activeBounds(), let layout = DisplayPlacement.snapshot(excluding: currentDisplayID),
              layout.placing(bounds.size) == bounds, !DisplayPlacement.dockOnDisplay(bounds) else {
            return .failure(Self.failure(409, "No ready GhostMac display. Check the layout and the Dock before moving a window.", "GhostMac 虚拟副屏尚未就绪。移窗前请检查屏幕布局和程序坞位置。"))
        }
        guard let point = DisplayPlacement.destination(for: window.bounds.size, in: bounds) else {
            return .failure(Self.failure(409, "The window does not fit on this display. Resize it before moving.", "副屏放不下这个窗口，请先缩小窗口再移动。"))
        }
        return GhostInput.moveWindow(window, to: point)
    }

    func destroy() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        guard !ControlGate.isBlocked else {
            return ["active": activeBounds() != nil, "destroyed": false, "error": Self.interrupted.localizedDescription]
        }
        let id = currentDisplayID
        displayObject = nil
        currentDisplayID = 0
        currentSize = .zero
        currentHiDPI = false
        StatusBarController.shared.syncVirtualDisplayMenuState(active: false)
        guard id != 0 else { return ["active": false, "destroyed": false] }
        let deadline = DispatchTime.now() + 2.0
        // CGDisplayIsOnline 可能在销毁后仍命中旧 ID，确认系统当前在线列表里确实已移除。
        while true {
            var displays = [CGDirectDisplayID](repeating: 0, count: 128)
            var count: UInt32 = 0
            if CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success,
               count < displays.count, !displays.prefix(Int(count)).contains(id) { break }
            guard .now() < deadline else {
                return ["active": true, "destroyed": false, "error": L10n.text("WindowServer still reports the display online.", "WindowServer 仍显示这块副屏在线。")]
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return ["active": false, "destroyed": true]
    }

    private func unlockedInfo(bounds registered: CGRect? = nil) -> [String: Any] {
        guard let bounds = registered ?? activeBounds() else { return ["active": false] }
        return [
            "active": true, "display_id": Int(currentDisplayID), "hidpi": currentHiDPI,
            "width": Int(currentSize.width), "height": Int(currentSize.height),
            "bounds_x": Int(bounds.origin.x), "bounds_y": Int(bounds.origin.y),
            "bounds_width": Int(bounds.size.width), "bounds_height": Int(bounds.size.height)
        ]
    }
}
