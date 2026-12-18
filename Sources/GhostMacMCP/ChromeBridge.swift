import Darwin
import Foundation
import Security

/// Chrome 启动的宿主和各个 MCP 客户端共用一条命令通道。不开放 TCP 端口。
enum ChromeBridge {
    static let name = "com.ghostmac.bridge"
    static let origin = "chrome-extension://koiobnohpdiiopchcokbeopcfofbdgnn/"
    static let messageLimit = 1024 * 1024
    static let unavailable = L10n.text("Chrome is not connected. Run ghost-mac-mcp --install-chrome-host, then reload the GhostMac extension in Chrome.", "Chrome 未连接。请运行 ghost-mac-mcp --install-chrome-host，然后在 Chrome 中重新加载 GhostMac 扩展。")
    static let uncertain = L10n.text("Chrome disconnected or timed out. The action may have run. Check the tab before retrying.", "Chrome 已断开或响应超时。操作可能已经执行，重试前请先查看标签页。")

    struct BridgeError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func manifest(executable: URL) -> [String: Any] {
        ["name": name, "description": "GhostMac Chrome Bridge", "type": "stdio",
         "path": executable.path, "allowed_origins": [origin]]
    }

    static func install(remove: Bool) throws {
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: !remove)
        let dir = support.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
        let path = dir.appendingPathComponent("\(name).json")
        if fm.fileExists(atPath: path.path) {
            let file = try Data(contentsOf: path)
            guard let old = try JSONSerialization.jsonObject(with: file) as? [String: Any],
                  old["name"] as? String == name, old["allowed_origins"] as? [String] == [origin] else {
                throw BridgeError(L10n.text("The existing manifest is not a GhostMac installation: \(path.path)", "现有配置不属于 GhostMac，未改动：\(path.path)"))
            }
        }
        if remove {
            if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
        } else {
            guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath(), ownCodeHash != nil else {
                throw BridgeError(L10n.text("Build and sign the executable before installing the native host.", "请先构建并签名可执行文件，再安装 Chrome 本机服务。"))
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: manifest(executable: binary), options: [.prettyPrinted, .sortedKeys])
            try data.write(to: path, options: .atomic)
        }
        let status = remove ? L10n.text("Removed", "已移除") : L10n.text("Installed", "已安装")
        print("\(status): \(path.path)")
    }

    // 只在与浏览器同一用户的系统临时目录绑定；不依赖启动器各自设置的 TMPDIR。
    static func socketPath() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard n > 1, n <= buffer.count else { throw BridgeError(L10n.text("Cannot locate the user temporary directory.", "找不到当前用户的临时目录。")) }
        let root = URL(fileURLWithPath: String(cString: buffer), isDirectory: true).appendingPathComponent("ghostmac", isDirectory: true).path
        guard mkdir(root, 0o700) == 0 || errno == EEXIST else { throw BridgeError(L10n.text("Cannot create the native host directory.", "无法创建 Chrome 本机服务目录。")) }
        var info = stat()
        guard lstat(root, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o077 == 0 else { throw BridgeError(L10n.text("Unsafe native host directory.", "本机服务目录的所有者或权限不符合要求。")) }
        return root + "/bridge.sock"
    }

    private static func codeHash(_ code: SecCode) -> Data? {
        var info: CFDictionary?
        var identity: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &identity) == errSecSuccess, let identity,
              SecCodeCopySigningInformation(identity, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    private static let ownCodeHash: Data? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return codeHash(code)
    }()

    // 既要核对 UID，也要核对内核给出的对端身份。仅知道套接字路径不能接收浏览器数据。
    static func trustedPeer(_ fd: Int32) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getpeereid(fd, &user, &group) == 0, user == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout.size(ofValue: token), let ownCodeHash else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code, codeHash(code) == ownCodeHash else { return false }
        return SecCodeCheckValidity(code, [], nil) == errSecSuccess
    }

    static func trustedChrome() -> Bool {
        var code: SecCode?, requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\" and identifier \"com.google.Chrome\""
        let attributes = [kSecGuestAttributePid as String: getppid()]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code, SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw BridgeError(L10n.text("Socket path is too long.", "本机通信路径过长。")) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let length = socklen_t(MemoryLayout.size(ofValue: address))
        address.sun_len = UInt8(length)
        return try withUnsafePointer(to: &address) { p in
            try p.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, length) }
        }
    }

    // 两侧都用 Native Messaging 的长度前缀，短读和半包要继续读，不能把残帧当作下一条消息。
    private static func wait(_ fd: Int32, event: Int16, until deadline: TimeInterval) throws {
        var item = pollfd(fd: fd, events: event, revents: 0)
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw BridgeError(uncertain) }
            let count = poll(&item, 1, Int32(min(60_000, ceil(remaining * 1000))))
            if count < 0 && errno == EINTR { continue }
            guard count > 0, item.revents & event != 0 else { throw BridgeError(uncertain) }
            return
        }
    }

    static func readMessage(_ fd: Int32, until deadline: TimeInterval) throws -> [String: Any] {
        func readBytes(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                var index = 0
                while index < count {
                    try wait(fd, event: Int16(POLLIN), until: deadline)
                    let n = read(fd, p.baseAddress?.advanced(by: index), count - index)
                    if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard n > 0 else { throw BridgeError(uncertain) }
                    index += n
                }
            }
            return data
        }
        let header = try readBytes(4)
        let count = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard (1...messageLimit).contains(count) else { throw BridgeError(L10n.text("Invalid native message length.", "原生消息长度无效。")) }
        guard let object = try JSONSerialization.jsonObject(with: readBytes(count)) as? [String: Any] else {
            throw BridgeError(L10n.text("Invalid native message.", "原生消息格式无效。"))
        }
        return object
    }

    static func writeMessage(_ message: [String: Any], to fd: Int32, until deadline: TimeInterval) throws {
        let payload = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        guard payload.count <= messageLimit else { throw BridgeError(L10n.text("Native message exceeds 1 MiB.", "原生消息超过 1 MiB，请减少单次发送的内容。")) }
        var data = withUnsafeBytes(of: UInt32(payload.count)) { Data($0) }
        data.append(payload)
        try data.withUnsafeBytes { buffer in
            var index = 0
            while index < buffer.count {
                try wait(fd, event: Int16(POLLOUT), until: deadline)
                let n = write(fd, buffer.baseAddress?.advanced(by: index), min(8192, buffer.count - index))
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw BridgeError(uncertain) }
                index += n
            }
        }
    }

    static func nonblocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw BridgeError(unavailable) }
    }

    private static func openConnection() throws -> Int32 {
        let path = try socketPath()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BridgeError(unavailable) }
        do {
            try nonblocking(fd)
            if try withAddress(path, { Darwin.connect(fd, $0, $1) }) != 0 {
                guard errno == EINPROGRESS else { throw BridgeError(unavailable) }
                try wait(fd, event: Int16(POLLOUT), until: ProcessInfo.processInfo.systemUptime + 1)
                var error: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { throw BridgeError(unavailable) }
            }
            guard trustedPeer(fd) else { throw BridgeError(L10n.text("Untrusted Chrome host. Reload the extension and use the same GhostMac binary for all clients.", "Chrome 本机服务身份校验失败。请让所有客户端使用同一份 GhostMac 程序，再重新加载扩展。")) }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static var isConnected: Bool {
        guard let fd = try? openConnection() else { return false }
        defer { close(fd) }
        let reply = try? readMessage(fd, until: ProcessInfo.processInfo.systemUptime + 1)
        return reply?["type"] as? String == "ready"
    }

    static func call(action: String, params: [String: Any] = [:]) -> Result<[String: Any], Error> {
        guard action == "upload" else { return exchange(action: action, params: params) }
        // 路径只在发起任务的 MCP 进程中解析。分块逐个确认，其他客户端在块之间仍可读取标签。
        return Result {
            var started: String?
            do {
                return try ChromeUpload.send(params) { packet in
                    let response = try exchange(action: action, params: packet).get()
                    if packet["phase"] as? String == "begin" { started = packet["upload_id"] as? String }
                    return response
                }
            } catch {
                // 只丢弃未提交的分块，绝不重试提交。
                if let started { _ = exchange(action: action, params: ["phase": "abort", "upload_id": started]) }
                throw error
            }
        }
    }

    private static func exchange(action: String, params: [String: Any]) -> Result<[String: Any], Error> {
        Result {
            let fd = try openConnection()
            defer { close(fd) }
            let deadline = ProcessInfo.processInfo.systemUptime + 12
            let id = UUID().uuidString
            // 宿主空闲才允许下发，等待期间发生的急停不能被跨进程排队吞掉。
            let greeting = try readMessage(fd, until: deadline)
            guard greeting["type"] as? String == "ready" else { throw BridgeError(unavailable) }
            let discarding = action == "upload" && params["phase"] as? String == "abort"
            if action != "list_tabs" && action != "read_page" && !discarding && ControlGate.isBlocked {
                throw BridgeError(L10n.text("Control is paused or this request was cancelled.", "操控已暂停或本次请求已取消。"))
            }
            try writeMessage(["id": id, "action": action, "params": params], to: fd, until: deadline)
            let response = try readMessage(fd, until: deadline)
            guard response["id"] as? String == id else { throw BridgeError(uncertain) }
            if let error = response["error"] as? String { throw BridgeError(error) }
            guard let result = response["result"] as? [String: Any] else { throw BridgeError(uncertain) }
            return result
        }
    }
}
