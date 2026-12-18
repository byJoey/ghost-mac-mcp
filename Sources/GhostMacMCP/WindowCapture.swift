import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

struct WindowInfo {
    let windowId: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect
    let layer: Int
    let isOnScreen: Bool

    func toDict() -> [String: Any] {
        return [
            "window_id": Int(windowId),
            "pid": Int(pid),
            "app": appName,
            "title": title,
            "x": Int(bounds.origin.x),
            "y": Int(bounds.origin.y),
            "width": Int(bounds.size.width),
            "height": Int(bounds.size.height),
            "on_screen": isOnScreen
        ]
    }
}

enum WindowCapture {
    static func listWindows(appFilter: String? = nil) -> [WindowInfo] {
        let options: CGWindowListOption = [.excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let needle = appFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [WindowInfo] = []

        for item in rawList {
            guard let layer = item[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let owner = item[kCGWindowOwnerName as String] as? String, !owner.isEmpty else { continue }
            if owner == "WindowManager" || owner == "Dock" || owner == "ControlCenter" { continue }

            guard let wid = item[kCGWindowNumber as String] as? UInt32,
                  let pidNum = item[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = item[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            if !validFrame(bounds) || bounds.width < 100 || bounds.height < 60 { continue }

            let title = (item[kCGWindowName as String] as? String) ?? ""
            let isOnScreen = (item[kCGWindowIsOnscreen as String] as? Bool) ?? false
            if title.isEmpty && !isOnScreen { continue }
            if owner == "CursorUIViewService" || owner == "NotificationCenter" || owner == "Wallpaper" { continue }

            if let needle = needle, !needle.isEmpty {
                let matchOwner = owner.lowercased().contains(needle)
                let runningApp = NSRunningApplication(processIdentifier: pidNum)
                let bundleId = runningApp?.bundleIdentifier?.lowercased() ?? ""
                let localized = runningApp?.localizedName?.lowercased() ?? ""
                if !matchOwner && !bundleId.contains(needle) && !localized.contains(needle) {
                    continue
                }
            }

            results.append(WindowInfo(
                windowId: wid,
                pid: pidNum,
                appName: owner,
                title: title,
                bounds: bounds,
                layer: layer,
                isOnScreen: isOnScreen
            ))
        }
        return results.sorted { a, b in
            if a.isOnScreen != b.isOnScreen { return a.isOnScreen }
            return (a.bounds.width * a.bounds.height) > (b.bounds.width * b.bounds.height)
        }
    }

    static func resolveWindow(windowId: Int?, app: String?, title: String? = nil) -> WindowInfo? {
        selectWindow(listWindows(), windowId: windowId, app: app, title: title) { pid in
            guard let running = NSRunningApplication(processIdentifier: pid) else { return [] }
            return [running.localizedName, running.bundleIdentifier].compactMap { $0 }
        }
    }

    // 先匹配应用再应用窗口条件。指定的任何一项不匹配，都不能扩大查找范围。
    static func selectWindow(_ windows: [WindowInfo], windowId: Int?, app: String?, title: String?,
                             aliases: (pid_t) -> [String] = { _ in [] }) -> WindowInfo? {
        guard windowId != nil || app != nil else { return nil }
        var candidates = windows
        if let app {
            candidates = bestMatches(candidates, query: app) { [$0.appName] + aliases($0.pid) }
        }
        if let windowId {
            guard windowId > 0 else { return nil }
            candidates = candidates.filter { Int($0.windowId) == windowId }
        }
        if let title {
            candidates = bestMatches(candidates, query: title) { [$0.title] }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private static func bestMatches<T>(_ items: [T], query: String, names: (T) -> [String]) -> [T] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        var exact = [T](), partial = [T]()
        for item in items {
            let fields = names(item).map { $0.lowercased() }
            if fields.contains(needle) { exact.append(item) }
            else if fields.contains(where: { $0.contains(needle) }) { partial.append(item) }
        }
        return exact.isEmpty ? partial : exact
    }

    static func resolvePid(pid: Int?, app: String?) -> (pid: pid_t, appName: String)? {
        guard pid != nil || app != nil else { return nil }
        var apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.processIdentifier > 0 }
        if let app {
            apps = bestMatches(apps, query: app) { [$0.localizedName, $0.bundleIdentifier].compactMap { $0 } }
        }
        if let pid {
            guard let id = pid_t(exactly: pid), id > 0 else { return nil }
            apps = apps.filter { $0.processIdentifier == id }
        }
        guard apps.count == 1, let target = apps.first, !target.isTerminated else { return nil }
        return (target.processIdentifier, target.localizedName ?? "PID \(target.processIdentifier)")
    }

    struct Capture {
        let base64: String
        let imgWidth: Int
        let imgHeight: Int
        let frame: CGRect
    }

    private static let captureSlot = DispatchSemaphore(value: 1)

    static func captureWindow(window: WindowInfo, maxDimension: Int = 1440) -> Result<Capture, Error> {
        guard CGPreflightScreenCaptureAccess() else {
            return .failure(failure(403, "Screen Recording permission is required for the MCP host.", "请为 MCP 宿主应用开启“屏幕录制”权限。"))
        }
        // 系统请求取消后也可能稍后才回调。旧任务未退出前不再分配新的截屏缓冲。
        guard captureSlot.wait(timeout: .now()) == .success else {
            return .failure(failure(503, "A previous capture has not finished. Try again later.", "上次截图尚未完成，请稍后重试。"))
        }
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<Capture, Error>?
        let task = Task {
            defer { captureSlot.signal(); done.signal() }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                guard let scWin = content.windows.first(where: { $0.windowID == window.windowId }),
                      scWin.owningApplication?.processID == window.pid, validFrame(scWin.frame) else {
                    throw failure(404, "Window is closed, minimized or no longer belongs to the target process.", "窗口已关闭、已最小化，或已不属于目标进程。")
                }
                let filter = SCContentFilter(desktopIndependentWindow: scWin)
                let config = SCStreamConfiguration()
                let frame = scWin.frame
                let maxDim = CGFloat(max(256, min(maxDimension, 4096)))
                let scale = min(max(1, CGFloat(filter.pointPixelScale)), maxDim / max(frame.width, frame.height))
                config.width = max(1, Int((frame.width * scale).rounded()))
                config.height = max(1, Int((frame.height * scale).rounded()))
                config.showsCursor = false
                config.scalesToFit = true
                config.ignoreShadowsSingleWindow = true
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                try Task.checkCancellation()
                guard let jpeg = encodeJPEG(cgImage: image, quality: 0.82) else {
                    throw failure(500, "Failed to encode JPEG", "截图转为 JPEG 失败。")
                }
                outcome = .success(Capture(base64: jpeg.base64EncodedString(), imgWidth: image.width,
                                           imgHeight: image.height, frame: frame))
            } catch {
                outcome = .failure(error)
            }
        }
        guard done.wait(timeout: .now() + 10) == .success else {
            task.cancel()
            return .failure(failure(504, "ScreenCaptureKit timed out. Check that the window is not minimized.", "ScreenCaptureKit 截图超时。请检查窗口是否已最小化。"))
        }
        return outcome ?? .failure(failure(500, "ScreenCaptureKit did not return a frame.", "ScreenCaptureKit 未返回画面。"))
    }

    static func validFrame(_ frame: CGRect) -> Bool {
        let values = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
        return values.allSatisfy { $0.isFinite && abs($0) <= CGFloat(Int32.max) }
            && frame.size.width > 0 && frame.size.height > 0
    }

    private static func failure(_ code: Int, _ english: String, _ chinese: String) -> NSError {
        NSError(domain: "GhostMac", code: code, userInfo: [NSLocalizedDescriptionKey: L10n.text(english, chinese)])
    }

    private static func encodeJPEG(cgImage: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
