import Foundation
import AppKit

final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private let statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let lastActionMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var pauseMenuItem: NSMenuItem!
    private var cursorMenuItem: NSMenuItem!
    private var badgeMenuItem: NSMenuItem!
    private var virtualDisplayMenuItem: NSMenuItem!
    private var idleWorkItem: DispatchWorkItem?

    private let lock = NSLock()
    private var _showVirtualCursor = true
    private var _showWindowBadge = true

    var isPaused: Bool {
        ControlGate.snapshot().paused
    }

    var showVirtualCursor: Bool {
        lock.lock(); defer { lock.unlock() }
        return _showVirtualCursor
    }

    var showWindowBadge: Bool {
        lock.lock(); defer { lock.unlock() }
        return _showWindowBadge
    }

    func setup() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateIcon(activeApp: nil)

        let menu = NSMenu()
        menu.autoenablesItems = false
        statusMenuItem.title = L10n.text("Status: Idle", "状态：空闲")
        lastActionMenuItem.title = L10n.text("Last: None", "最近：暂无操作")
        statusMenuItem.isEnabled = false
        lastActionMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(lastActionMenuItem)
        menu.addItem(NSMenuItem.separator())

        pauseMenuItem = NSMenuItem(title: L10n.text("Pause Control (Emergency Stop)", "暂停操控"), action: #selector(togglePause), keyEquivalent: "")
        pauseMenuItem.target = self
        menu.addItem(pauseMenuItem)

        cursorMenuItem = NSMenuItem(title: L10n.text("Show Virtual Cursor", "显示虚拟光标"), action: #selector(toggleCursor), keyEquivalent: "")
        cursorMenuItem.target = self
        cursorMenuItem.state = .on
        menu.addItem(cursorMenuItem)

        badgeMenuItem = NSMenuItem(title: L10n.text("Show Window Control Badge", "显示窗口控制标记"), action: #selector(toggleBadge), keyEquivalent: "")
        badgeMenuItem.target = self
        badgeMenuItem.state = .on
        menu.addItem(badgeMenuItem)

        virtualDisplayMenuItem = NSMenuItem(title: L10n.text("Virtual Display (AI Canvas)", "虚拟副屏"), action: #selector(toggleVirtualDisplay), keyEquivalent: "")
        virtualDisplayMenuItem.target = self
        virtualDisplayMenuItem.state = .off
        menu.addItem(virtualDisplayMenuItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: L10n.text("Quit GhostMac", "退出 GhostMac"), action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
    }

    func beginActivity(app: String, action: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.idleWorkItem?.cancel()
            self.statusMenuItem.title = self.isPaused
                ? L10n.text("Status: Paused", "状态：已暂停")
                : L10n.text("Active: \(app)", "正在操作：\(app)")
            self.lastActionMenuItem.toolTip = nil
            self.lastActionMenuItem.title = L10n.text("Last: \(action) (\(app))", "最近：\(L10n.actionNames[action] ?? action) · \(app)")
            self.updateIcon(activeApp: app)
        }
    }

    func endActivity() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.idleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.statusMenuItem.title = self.isPaused
                    ? L10n.text("Status: Paused", "状态：已暂停")
                    : L10n.text("Status: Idle", "状态：空闲")
                self.updateIcon(activeApp: nil)
            }
            self.idleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
        }
    }

    private func updateIcon(activeApp: String?) {
        guard let button = statusItem?.button else { return }
        let symbolName: String
        if isPaused {
            symbolName = "pause.circle"
        } else if activeApp != nil {
            symbolName = "cursorarrow.click.2"
        } else {
            symbolName = "cursorarrow.rays"
        }

        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "GhostMac") {
            img.isTemplate = true
            button.image = img
        }
        button.imagePosition = .imageLeading

        if isPaused {
            button.title = L10n.text(" Paused", " 已暂停")
        } else if let app = activeApp, !app.isEmpty {
            let short = String(app.prefix(12))
            button.title = " \(short)"
        } else {
            button.title = ""
        }
    }

    @objc private func togglePause() {
        let paused = ControlGate.toggle()
        if paused {
            VirtualCursorController.shared.hideImmediately()
            WindowBadgeController.shared.hideAllImmediately()
        }
        virtualDisplayMenuItem.isEnabled = !paused

        pauseMenuItem.title = paused
            ? L10n.text("Resume Control", "恢复操控")
            : L10n.text("Pause Control (Emergency Stop)", "暂停操控")
        statusMenuItem.title = paused
            ? L10n.text("Status: Paused", "状态：已暂停")
            : L10n.text("Status: Idle", "状态：空闲")
        updateIcon(activeApp: nil)
    }

    @objc private func toggleCursor() {
        lock.lock()
        _showVirtualCursor.toggle()
        let show = _showVirtualCursor
        lock.unlock()

        cursorMenuItem.state = show ? .on : .off
        if !show {
            VirtualCursorController.shared.hideImmediately()
        }
    }

    @objc private func toggleBadge() {
        lock.lock()
        _showWindowBadge.toggle()
        let show = _showWindowBadge
        lock.unlock()

        badgeMenuItem.state = show ? .on : .off
        if !show {
            WindowBadgeController.shared.hideAllImmediately()
        }
    }

    func syncVirtualDisplayMenuState(active: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.virtualDisplayMenuItem?.state = active ? .on : .off
        }
    }

    @objc private func toggleVirtualDisplay() {
        let stamp = ControlGate.snapshot()
        guard !stamp.paused else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            ControlGate.run(stamp) {
                guard !ControlGate.isBlocked else { return }
                let error: String?
                if VirtualDisplayManager.shared.isActive {
                    error = VirtualDisplayManager.shared.destroy()["error"] as? String
                } else if case .failure(let failure) = VirtualDisplayManager.shared.create() {
                    error = failure.localizedDescription
                } else { error = nil }
                // 不用模态警告框，副屏启动失败时也不能打断前台工作。
                DispatchQueue.main.async {
                    self.lastActionMenuItem.title = error == nil
                        ? L10n.text("Last: Virtual display updated", "最近：已切换虚拟副屏")
                        : L10n.text("Last: Virtual display unavailable", "最近：虚拟副屏不可用")
                    self.lastActionMenuItem.toolTip = error
                }
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
