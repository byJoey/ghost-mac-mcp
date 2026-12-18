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

            if bounds.width < 100 || bounds.height < 60 { continue }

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
        let all = listWindows(appFilter: windowId == nil ? app : nil)
        if let wid = windowId {
            return all.first(where: { Int($0.windowId) == wid })
        }
        var candidates = all
        if let title = title, !title.isEmpty {
            let t = title.lowercased()
            let matched = candidates.filter { $0.title.lowercased().contains(t) }
            if !matched.isEmpty {
                candidates = matched
            }
        }
        // Prefer largest non-tiny window that is onScreen, otherwise largest window
        return candidates.sorted { a, b in
            if a.isOnScreen != b.isOnScreen { return a.isOnScreen }
            return (a.bounds.width * a.bounds.height) > (b.bounds.width * b.bounds.height)
        }.first
    }

    static func resolvePid(pid: Int?, app: String?) -> (pid: pid_t, appName: String)? {
        if let p = pid {
            let name = NSRunningApplication(processIdentifier: pid_t(p))?.localizedName ?? "PID \(p)"
            return (pid_t(p), name)
        }
        if let app = app, !app.isEmpty {
            let needle = app.lowercased()
            for running in NSWorkspace.shared.runningApplications {
                let loc = running.localizedName?.lowercased() ?? ""
                let bid = running.bundleIdentifier?.lowercased() ?? ""
                if loc.contains(needle) || bid.contains(needle) {
                    return (running.processIdentifier, running.localizedName ?? app)
                }
            }
            if let win = resolveWindow(windowId: nil, app: app) {
                return (win.pid, win.appName)
            }
        }
        return nil
    }

    static func captureWindow(window: WindowInfo, maxDimension: Int = 1440) -> Result<(base64: String, imgWidth: Int, imgHeight: Int), Error> {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<(base64: String, imgWidth: Int, imgHeight: Int), Error> = .failure(
            NSError(domain: "GhostMac", code: -1, userInfo: [NSLocalizedDescriptionKey: "ScreenCaptureKit timed out"])
        )

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let scWin = content.windows.first(where: { $0.windowID == window.windowId }) else {
                    outcome = .failure(NSError(
                        domain: "GhostMac",
                        code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "Window \(window.windowId) not found in ScreenCaptureKit (it may be minimized or closed)."]
                    ))
                    sem.signal()
                    return
                }

                let filter = SCContentFilter(desktopIndependentWindow: scWin)
                let config = SCStreamConfiguration()
                let scale: CGFloat = 2.0
                var targetW = scWin.frame.width * scale
                var targetH = scWin.frame.height * scale
                let maxDim = CGFloat(max(256, min(maxDimension, 4096)))
                if max(targetW, targetH) > maxDim {
                    let ratio = maxDim / max(targetW, targetH)
                    targetW = floor(targetW * ratio)
                    targetH = floor(targetH * ratio)
                }
                config.width = max(1, Int(targetW))
                config.height = max(1, Int(targetH))
                config.showsCursor = false
                config.scalesToFit = true

                let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                if let jpegData = encodeJPEG(cgImage: cgImage, quality: 0.82) {
                    outcome = .success((jpegData.base64EncodedString(), cgImage.width, cgImage.height))
                } else {
                    outcome = .failure(NSError(domain: "GhostMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to encode JPEG"]))
                }
            } catch {
                outcome = .failure(error)
            }
            sem.signal()
        }

        _ = sem.wait(timeout: .now() + 10.0)
        return outcome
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
