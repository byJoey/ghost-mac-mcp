import Foundation
import CoreGraphics

final class SkyLightBridge {
    static let shared = SkyLightBridge()

    private typealias SLSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias SLPSPostEventRecordToFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias SLSMoveWindowFn = @convention(c) (Int32, CGWindowID, UnsafePointer<CGPoint>) -> CGError
    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus

    private let slsMainConnectionID: SLSMainConnectionIDFn?
    private let slpsPostEventRecordTo: SLPSPostEventRecordToFn?
    private let slsMoveWindow: SLSMoveWindowFn?
    private let getProcessForPID: GetProcessForPIDFn?

    var isAvailable: Bool {
        slpsPostEventRecordTo != nil && getProcessForPID != nil
    }

    private init() {
        let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let appSvc = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)

        slsMainConnectionID = sl.flatMap { dlsym($0, "SLSMainConnectionID") }.map { unsafeBitCast($0, to: SLSMainConnectionIDFn.self) }
        slpsPostEventRecordTo = sl.flatMap { dlsym($0, "SLPSPostEventRecordTo") }.map { unsafeBitCast($0, to: SLPSPostEventRecordToFn.self) }
        slsMoveWindow = sl.flatMap { dlsym($0, "SLSMoveWindow") }.map { unsafeBitCast($0, to: SLSMoveWindowFn.self) }
        getProcessForPID = appSvc.flatMap { dlsym($0, "GetProcessForPID") }.map { unsafeBitCast($0, to: GetProcessForPIDFn.self) }
    }

    /// Sends a synthetic key-window focus record directly to a background process via SkyLight
    /// without raising the window or stealing foreground focus from the user.
    @discardableResult
    func makeKeyWindowInBackground(pid: pid_t, windowId: CGWindowID) -> Bool {
        guard let post = slpsPostEventRecordTo, let getPsn = getProcessForPID else { return false }
        var psn: [UInt32] = [0, 0]
        let status = psn.withUnsafeMutableBytes { raw -> OSStatus in
            getPsn(pid, raw.baseAddress!)
        }
        guard status == noErr else { return false }

        var wid = windowId
        var bytes1 = [UInt8](repeating: 0, count: 0xF8)
        bytes1[0x04] = 0xF8
        bytes1[0x08] = 0x01
        bytes1[0x3A] = 0x10
        withUnsafeBytes(of: &wid) { raw in
            for i in 0..<4 { bytes1[0x3C + i] = raw[i] }
        }
        for i in 0x20..<0x30 { bytes1[i] = 0xFF }

        var bytes2 = bytes1
        bytes2[0x08] = 0x02

        return psn.withUnsafeMutableBytes { raw -> Bool in
            let err1 = post(raw.baseAddress!, &bytes1)
            let err2 = post(raw.baseAddress!, &bytes2)
            return err1 == .success && err2 == .success
        }
    }

    /// Moves a window to a target screen coordinate (including onto a virtual display)
    /// without activating or focusing the application.
    @discardableResult
    func moveWindow(windowId: CGWindowID, to point: CGPoint) -> Bool {
        guard let getCid = slsMainConnectionID, let move = slsMoveWindow else { return false }
        let cid = getCid()
        var pt = point
        return move(cid, windowId, &pt) == .success
    }
}
