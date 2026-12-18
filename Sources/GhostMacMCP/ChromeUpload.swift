import Darwin
import Foundation
import UniformTypeIdentifiers

/// 文件只由 MCP 进程打开。扩展收到的是文件名和内容，不能让网页指定本地路径。
enum ChromeUpload {
    typealias Object = [String: Any]
    private typealias Problem = ChromeBridge.BridgeError
    static let maxFiles = 16
    private static let maxBytes: Int64 = 512 * 1024 * 1024
    // 编码后连同 JSON 字段不能超过原生消息的 1 MiB 上限。
    private static let chunkBytes = 512 * 1024

    static func validPaths(_ raw: Any?) -> Bool {
        guard let paths = raw as? [String], (1...maxFiles).contains(paths.count) else { return false }
        return paths.allSatisfy { path in
            path.hasPrefix("/") && !path.hasSuffix("/") && !path.utf8.contains(0) && path.utf8.count < Int(PATH_MAX)
        }
    }

    private struct Source {
        let path: String
        let original: stat
        let handle: FileHandle

        init(_ path: String, index: Int) throws {
            let invalid = Problem(L10n.text("File \(index + 1) must be a readable regular file, not a symbolic link.",
                                            "第 \(index + 1) 项须为可读取的普通文件，不能是符号链接。"))
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw invalid }
            // 检查后路径仍可能被换成管道或链接。打开时禁止阻塞和跟随末端链接，并核对文件身份。
            let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw invalid }
            self.path = path
            original = info
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard unchanged else { throw invalid }
        }

        var unchanged: Bool {
            var info = stat(), current = stat()
            return fstat(handle.fileDescriptor, &info) == 0 && lstat(path, &current) == 0 &&
                info.st_mode & S_IFMT == S_IFREG && info.st_dev == original.st_dev && info.st_ino == original.st_ino &&
                current.st_dev == info.st_dev && current.st_ino == info.st_ino && info.st_size == original.st_size &&
                info.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec && info.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec &&
                info.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec && info.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
        }

        var metadata: Object {
            let name = (path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            let mime = ext.isEmpty ? nil : UTType(filenameExtension: ext)?.preferredMIMEType
            let time = original.st_mtimespec
            return ["name": name, "size": original.st_size, "type": mime ?? "application/octet-stream",
                    "lastModified": time.tv_sec * 1000 + time.tv_nsec / 1_000_000]
        }
    }

    static func send(_ args: Object, request: (Object) throws -> Object) throws -> Object {
        guard let tab = args["tab_id"] as? Int, let document = args["document_id"] as? String,
              let selector = args["selector"] as? String, let paths = args["paths"] as? [String], validPaths(paths) else {
            throw Problem(L10n.text("Specify the target and 1–16 absolute file paths.", "请指定目标和 1 到 16 个文件的绝对路径。"))
        }
        var sources: [Source] = []
        defer { for file in sources { try? file.handle.close() } }
        var remaining = maxBytes
        for (index, path) in paths.enumerated() {
            let file = try Source(path, index: index)
            guard file.original.st_size <= remaining else {
                throw Problem(L10n.text("The files exceed 512 MiB in total.", "文件总大小不能超过 512 MiB。"))
            }
            remaining -= file.original.st_size
            sources.append(file)
        }

        let id = UUID().uuidString
        func acknowledge(_ message: Object) throws {
            let reply = try request(message)
            guard let ok = reply["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue else {
                throw Problem(L10n.text("Chrome did not acknowledge the transfer.", "Chrome 未确认收到文件数据。"))
            }
        }
        try acknowledge(["phase": "begin", "upload_id": id, "tab_id": tab, "document_id": document,
                         "selector": selector, "files": sources.map(\.metadata)])
        let changed = Problem(L10n.text("A file changed or could not be read. No files were attached.",
                                        "文件已变动或无法读取，未选择任何文件。"))
        for (index, file) in sources.enumerated() {
            var offset = 0
            while offset < file.original.st_size {
                // 桥接与 JSON 编码产生的临时对象不等到整批上传结束才释放。
                try autoreleasepool {
                    let count = min(chunkBytes, Int(file.original.st_size) - offset)
                    guard let bytes = try? file.handle.read(upToCount: count), !bytes.isEmpty, file.unchanged else { throw changed }
                    try acknowledge(["phase": "chunk", "upload_id": id, "index": index, "offset": offset,
                                     "data": bytes.base64EncodedString()])
                    offset += bytes.count
                }
            }
        }
        guard sources.allSatisfy(\.unchanged) else { throw changed }
        return try request(["phase": "commit", "upload_id": id])
    }
}
