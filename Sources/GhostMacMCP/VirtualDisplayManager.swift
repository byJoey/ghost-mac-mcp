import Foundation
import CoreGraphics
import ObjectiveC.runtime
import ObjectiveC.message

final class VirtualDisplayManager {
    static let shared = VirtualDisplayManager()

    private let lock = NSLock()
    private var displayObject: AnyObject?
    private var currentDisplayID: CGDirectDisplayID = 0
    private var currentSize: CGSize = .zero

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return displayObject != nil && currentDisplayID != 0
    }

    var info: [String: Any] {
        lock.lock(); defer { lock.unlock() }
        if displayObject == nil || currentDisplayID == 0 {
            return ["active": false]
        }
        let bounds = CGDisplayBounds(currentDisplayID)
        return [
            "active": true,
            "display_id": Int(currentDisplayID),
            "width": Int(currentSize.width),
            "height": Int(currentSize.height),
            "bounds_x": Int(bounds.origin.x),
            "bounds_y": Int(bounds.origin.y),
            "bounds_width": Int(bounds.size.width),
            "bounds_height": Int(bounds.size.height)
        ]
    }

    func create(width: Int = 1440, height: Int = 900, hiDPI: Bool = false) -> Result<[String: Any], Error> {
        lock.lock(); defer { lock.unlock() }
        if displayObject != nil && currentDisplayID != 0 {
            return .success(unlockedInfo())
        }

        guard let descCls = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let settingsCls = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeCls = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type,
              let dispCls = NSClassFromString("CGVirtualDisplay") as? NSObject.Type else {
            return .failure(NSError(domain: "GhostMac", code: 501, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay private classes unavailable on this macOS version."]))
        }

        let w = UInt32(max(800, min(width, 3840)))
        let h = UInt32(max(600, min(height, 2160)))
        let maxW = hiDPI ? w * 2 : w
        let maxH = hiDPI ? h * 2 : h

        let desc = descCls.init()
        desc.setValue("GhostMac AI Display", forKey: "name")
        desc.setValue(NSNumber(value: maxW), forKey: "maxPixelsWide")
        desc.setValue(NSNumber(value: maxH), forKey: "maxPixelsHigh")
        desc.setValue(NSValue(size: NSSize(width: 400, height: 250)), forKey: "sizeInMillimeters")
        desc.setValue(NSNumber(value: UInt32(0x1234)), forKey: "vendorID")
        desc.setValue(NSNumber(value: UInt32(0x5678)), forKey: "productID")
        desc.setValue(NSNumber(value: UInt32(0x0001)), forKey: "serialNum")
        desc.setValue(DispatchQueue.main, forKey: "queue")

        // Allocate and call -[CGVirtualDisplay initWithDescriptor:]
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> AnyObject?
        typealias InitDescFn = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?
        let allocSel = NSSelectorFromString("alloc")
        let initDescSel = NSSelectorFromString("initWithDescriptor:")

        let allocImp = unsafeBitCast(method_getImplementation(class_getClassMethod(dispCls, allocSel)!), to: AllocFn.self)
        guard let rawDisp = allocImp(dispCls, allocSel) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate CGVirtualDisplay"]))
        }
        guard let initDescMethod = class_getInstanceMethod(dispCls, initDescSel) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay missing initWithDescriptor:"]))
        }
        let initDescImp = unsafeBitCast(method_getImplementation(initDescMethod), to: InitDescFn.self)
        guard let disp = initDescImp(rawDisp, initDescSel, desc) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay initWithDescriptor: returned nil"]))
        }

        // Create CGVirtualDisplayMode via -[CGVirtualDisplayMode initWithWidth:height:refreshRate:]
        typealias InitModeFn = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> AnyObject?
        let initModeSel = NSSelectorFromString("initWithWidth:height:refreshRate:")
        let allocModeImp = unsafeBitCast(method_getImplementation(class_getClassMethod(modeCls, allocSel)!), to: AllocFn.self)
        guard let rawMode = allocModeImp(modeCls, allocSel),
              let initModeMethod = class_getInstanceMethod(modeCls, initModeSel) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate CGVirtualDisplayMode"]))
        }
        let initModeImp = unsafeBitCast(method_getImplementation(initModeMethod), to: InitModeFn.self)
        guard let mode = initModeImp(rawMode, initModeSel, w, h, 60.0) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplayMode init returned nil"]))
        }

        let settings = settingsCls.init()
        settings.setValue(NSNumber(value: hiDPI ? 1 : 0), forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")

        // Apply settings via -[CGVirtualDisplay applySettings:]
        typealias ApplyFn = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
        let applySel = NSSelectorFromString("applySettings:")
        guard let applyMethod = class_getInstanceMethod(dispCls, applySel) else {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay missing applySettings:"]))
        }
        let applyImp = unsafeBitCast(method_getImplementation(applyMethod), to: ApplyFn.self)
        let ok = applyImp(disp, applySel, settings).boolValue
        if !ok {
            return .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "CGVirtualDisplay applySettings: returned false"]))
        }

        let dispID = (disp.value(forKey: "displayID") as? NSNumber)?.uint32Value ?? 0
        displayObject = disp
        currentDisplayID = dispID
        currentSize = CGSize(width: Int(w), height: Int(h))

        // Wait briefly for WindowServer to register display bounds
        Thread.sleep(forTimeInterval: 0.35)
        StatusBarController.shared.syncVirtualDisplayMenuState(active: true)
        return .success(unlockedInfo())
    }

    func destroy() -> [String: Any] {
        lock.lock()
        let had = (displayObject != nil)
        displayObject = nil
        currentDisplayID = 0
        currentSize = .zero
        lock.unlock()

        StatusBarController.shared.syncVirtualDisplayMenuState(active: false)
        return ["active": false, "destroyed": had]
    }

    private func unlockedInfo() -> [String: Any] {
        let bounds = CGDisplayBounds(currentDisplayID)
        return [
            "active": true,
            "display_id": Int(currentDisplayID),
            "width": Int(currentSize.width),
            "height": Int(currentSize.height),
            "bounds_x": Int(bounds.origin.x),
            "bounds_y": Int(bounds.origin.y),
            "bounds_width": Int(bounds.size.width),
            "bounds_height": Int(bounds.size.height)
        ]
    }
}
