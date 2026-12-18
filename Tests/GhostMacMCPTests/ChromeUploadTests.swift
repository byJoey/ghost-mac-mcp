import Darwin
import Foundation
import Testing
@testable import GhostMacMCP

struct ChromeUploadTests {
    private typealias Object = [String: Any]
    private let fm = FileManager.default

    private func temporaryFiles(_ body: (URL) throws -> Void) throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        try body(dir)
    }

    private func args(_ urls: [URL]) -> Object {
        ["tab_id": 7, "document_id": "page-1", "selector": "#file", "paths": urls.map(\.path)]
    }

    @Test func pathsMustIdentifyLocalFiles() {
        let invalid: [Any] = [NSNull(), "x", [], [1], ["/ok", false], [""], ["x"], ["~/x"], ["file:///x"], ["/"],
                              ["/tmp/"], ["/x\0y"], ["/" + String(repeating: "x", count: Int(PATH_MAX))],
                              Array(repeating: "/x", count: 17)]
        for value in invalid { #expect(!ChromeUpload.validPaths(value)) }
        #expect(ChromeUpload.validPaths((0..<16).map { "/tmp/文件 \($0).txt" }))
    }

    @Test func binaryAndEmptyFilesStayInOrderWithoutDisclosingPaths() throws {
        try temporaryFiles { dir in
            let urls = ["空.txt", "测试 文件.bin", "附件.txt"].map { dir.appendingPathComponent($0) }
            let contents = [Data(), Data(repeating: 255, count: 1024 * 1024) + Data([0, 123, 42]), Data("你好".utf8)]
            for (url, bytes) in zip(urls, contents) { try bytes.write(to: url) }
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.125)], ofItemAtPath: urls[1].path)
            var phases: [String] = [], ids = Set<String>(), received = [Data(), Data(), Data()]
            let result = try ChromeUpload.send(args(urls)) { message in
                let phase = try #require(message["phase"] as? String)
                phases.append(phase)
                ids.insert(try #require(message["upload_id"] as? String))
                let wire = try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "action": "upload", "params": message], options: .withoutEscapingSlashes)
                #expect(wire.count < ChromeBridge.messageLimit)
                #expect(wire.range(of: Data(dir.path.utf8)) == nil)
                switch phase {
                case "begin":
                    #expect(Set(message.keys) == ["phase", "upload_id", "tab_id", "document_id", "selector", "files"])
                    #expect(message["tab_id"] as? Int == 7)
                    #expect(message["document_id"] as? String == "page-1")
                    #expect(message["selector"] as? String == "#file")
                    let files = try #require(message["files"] as? [Object])
                    try #require(files.count == 3)
                    for (index, file) in files.enumerated() {
                        #expect(Set(file.keys) == ["name", "size", "type", "lastModified"])
                        #expect(file["name"] as? String == urls[index].lastPathComponent)
                        #expect((file["size"] as? NSNumber)?.intValue == contents[index].count)
                    }
                    #expect(files[0]["type"] as? String == "text/plain")
                    #expect(files[1]["lastModified"] as? Int == 1_700_000_000_125)
                case "chunk":
                    #expect(Set(message.keys) == ["phase", "upload_id", "index", "offset", "data"])
                    let index = try #require(message["index"] as? Int)
                    try #require(received.indices.contains(index))
                    #expect(message["offset"] as? Int == received[index].count)
                    let encoded = try #require(message["data"] as? String)
                    let bytes = try #require(Data(base64Encoded: encoded))
                    #expect((1...512 * 1024).contains(bytes.count))
                    received[index].append(bytes)
                case "commit":
                    #expect(Set(message.keys) == ["phase", "upload_id"])
                    return ["ok": true, "count": 3]
                default: Issue.record("意外的上传阶段")
                }
                return ["ok": true]
            }
            #expect(result["count"] as? Int == 3)
            #expect(ids.count == 1)
            #expect(ids.allSatisfy { UUID(uuidString: $0) != nil })
            #expect(phases == ["begin", "chunk", "chunk", "chunk", "chunk", "commit"])
            #expect(received == contents)
        }
    }

    @Test func invalidSecondFileFailsBeforeBegin() throws {
        try temporaryFiles { dir in
            let file = dir.appendingPathComponent("first"), link = dir.appendingPathComponent("link")
            let pipe = dir.appendingPathComponent("pipe"), missing = dir.appendingPathComponent("missing")
            try Data([1]).write(to: file)
            try fm.createSymbolicLink(at: link, withDestinationURL: file)
            try #require(mkfifo(pipe.path, 0o600) == 0)
            let large = dir.appendingPathComponent("sparse")
            try Data().write(to: large)
            let handle = try FileHandle(forWritingTo: large)
            try handle.truncate(atOffset: 512 * 1024 * 1024)
            try handle.close()
            for invalid in [link, pipe, dir, missing, URL(fileURLWithPath: "/dev/null"), large] {
                do {
                    _ = try ChromeUpload.send(args([file, invalid])) { _ in
                        Issue.record("文件尚未全部通过检查就发送了数据")
                        return ["ok": false]
                    }
                    Issue.record("未拒绝非法文件")
                } catch let error as ChromeBridge.BridgeError {
                    #expect(!error.localizedDescription.contains(dir.path))
                }
            }
        }
    }

    @Test func fileChangedOrReplacedBeforeCommit() throws {
        try temporaryFiles { dir in
            let file = dir.appendingPathComponent("source")
            for replace in [false, true] {
                try Data([1, 2]).write(to: file)
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
                var phases: [String] = []
                #expect(throws: ChromeBridge.BridgeError.self) {
                    try ChromeUpload.send(args([file])) { message in
                        let phase = try #require(message["phase"] as? String)
                        phases.append(phase)
                        if phase == "chunk" { try Data([3, 4]).write(to: file, options: replace ? .atomic : []) }
                        return ["ok": true]
                    }
                }
                #expect(phases == ["begin", "chunk"])
            }
        }
    }

    @Test func changedContentIsNotForwarded() throws {
        try temporaryFiles { dir in
            let file = dir.appendingPathComponent("changing")
            try Data([1]).write(to: file)
            var phases: [String] = []
            #expect(throws: ChromeBridge.BridgeError.self) {
                try ChromeUpload.send(args([file])) { message in
                    let phase = try #require(message["phase"] as? String)
                    phases.append(phase)
                    if phase == "begin" { try Data([3, 4]).write(to: file) }
                    return ["ok": true]
                }
            }
            #expect(phases == ["begin"])
        }
    }

    @Test func noCommitOrReplayWithoutAcknowledgment() throws {
        try temporaryFiles { dir in
            let file = dir.appendingPathComponent("a.txt")
            try Data([7]).write(to: file)
            for reject in ["begin", "chunk"] {
                var phases: [String] = []
                #expect(throws: ChromeBridge.BridgeError.self) {
                    try ChromeUpload.send(args([file])) { message in
                        let phase = try #require(message["phase"] as? String)
                        phases.append(phase)
                        return phase == reject ? ["ok": 1] : ["ok": true]
                    }
                }
                #expect(phases == (reject == "begin" ? ["begin"] : ["begin", "chunk"]))
            }
        }
    }
}
