import Darwin
import Foundation

extension ChromeBridge {
    /// 每次只交给扩展一条指令。连接断开后不重放，避免重复提交操作。
    static func serve(path: String, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) throws {
        let owner = open(path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard owner >= 0 else { throw BridgeError(L10n.text("Cannot open the native host lock.", "无法打开本机服务的锁文件。")) }
        defer { close(owner) }
        guard flock(owner, LOCK_EX | LOCK_NB) == 0 else {
            throw BridgeError(L10n.text("A different Chrome profile is already connected.", "另一个 Chrome 用户配置已连接，请先断开它。"))
        }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw BridgeError(L10n.text("Could not open the native host socket.", "无法打开本机服务的通信套接字。")) }
        defer { close(listener) }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else {
                throw BridgeError(L10n.text("Refusing to replace a non-GhostMac file.", "现有文件不属于 GhostMac，未覆盖。"))
            }
        }
        guard try withAddress(path, { Darwin.bind(listener, $0, $1) }) == 0 else { throw BridgeError(L10n.text("Cannot bind the native host socket.", "无法绑定本机服务的通信套接字。")) }
        defer { unlink(path) }
        guard chmod(path, 0o600) == 0, listen(listener, 8) == 0 else { throw BridgeError(L10n.text("Cannot listen for MCP clients.", "无法接收 MCP 客户端连接。")) }
        try nonblocking(output)
        try writeMessage(["type": "ready"], to: output, until: ProcessInfo.processInfo.systemUptime + 2)
        while true {
            var fds = [pollfd(fd: input, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
            let count = poll(&fds, 2, -1)
            if count < 0 && errno == EINTR { continue }
            // 空闲时收到输入说明扩展已断开或出现游离回复，旧连接不复用。
            guard count > 0, fds[0].revents == 0, fds[1].revents & Int16(POLLIN) != 0 else { return }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { continue }
            defer { close(client) }
            // 原生宿主常驻，每个分块转发后立即释放 JSON 编解码的临时对象。
            try autoreleasepool {
                guard trustedPeer(client), (try? nonblocking(client)) != nil else { return }
                let greetingDeadline = ProcessInfo.processInfo.systemUptime + 2
                guard (try? writeMessage(["type": "ready"], to: client, until: greetingDeadline)) != nil,
                      let request = try? readMessage(client, until: greetingDeadline),
                      let id = request["id"] as? String, UUID(uuidString: id) != nil,
                      let action = request["action"] as? String,
                      ["list_tabs", "open_tab", "close_tab", "read_page", "click", "fill", "upload", "eval"].contains(action),
                      request["params"] is [String: Any] else { return }
                let deadline = ProcessInfo.processInfo.systemUptime + 10
                try writeMessage(request, to: output, until: deadline)
                let reply = try readMessage(input, until: deadline)
                guard reply["id"] as? String == id else { throw BridgeError(uncertain) }
                try? writeMessage(reply, to: client, until: deadline)
            }
        }
    }
}
