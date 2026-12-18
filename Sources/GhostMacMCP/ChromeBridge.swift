import Foundation
import Network

final class ChromeBridge {
    static let shared = ChromeBridge()

    private let queue = DispatchQueue(label: "ghost.mac.chrome.bridge")
    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private var pending: [String: (DispatchSemaphore, Result<[String: Any], Error>?)] = [:]
    private let lock = NSLock()
    private(set) var port: UInt16 = 18765

    var isConnected: Bool {
        lock.lock(); defer { lock.unlock() }
        return activeConnection != nil
    }

    func start(port: UInt16 = 18765) {
        self.port = port
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in
                self?.acceptConnection(conn)
            }
            l.stateUpdateHandler = { _ in }
            l.start(queue: queue)
            listener = l
        } catch {
            // Port may already be bound by another GhostMac instance; fail gracefully
        }
    }

    private func acceptConnection(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                if let old = self.activeConnection, old !== conn {
                    old.cancel()
                }
                self.activeConnection = conn
                self.lock.unlock()
                self.receiveLoop(conn)
            case .failed(_), .cancelled:
                self.lock.lock()
                if self.activeConnection === conn {
                    self.activeConnection = nil
                }
                self.lock.unlock()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] data, context, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.handleIncoming(data)
            }
            if error == nil {
                self.receiveLoop(conn)
            } else {
                self.lock.lock()
                if self.activeConnection === conn {
                    self.activeConnection = nil
                }
                self.lock.unlock()
            }
        }
    }

    private func handleIncoming(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if json["type"] as? String == "ping" {
            sendRaw(["type": "pong"])
            return
        }
        guard let reqId = json["id"] as? String else { return }

        lock.lock()
        guard let entry = pending[reqId] else {
            lock.unlock()
            return
        }
        let result: Result<[String: Any], Error>
        if let errMsg = json["error"] as? String, !errMsg.isEmpty {
            result = .failure(NSError(domain: "GhostMacChrome", code: 500, userInfo: [NSLocalizedDescriptionKey: errMsg]))
        } else if let resDict = json["result"] as? [String: Any] {
            result = .success(resDict)
        } else {
            result = .success(["result": json["result"] ?? NSNull()])
        }
        pending[reqId] = (entry.0, result)
        lock.unlock()
        entry.0.signal()
    }

    private func sendRaw(_ obj: [String: Any]) {
        lock.lock()
        let conn = activeConnection
        lock.unlock()
        guard let conn = conn,
              let data = try? JSONSerialization.data(withJSONObject: obj, options: []) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
        conn.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
    }

    func call(action: String, params: [String: Any] = [:], timeout: TimeInterval = 10.0) -> Result<[String: Any], Error> {
        lock.lock()
        let conn = activeConnection
        lock.unlock()

        guard let conn = conn else {
            return .failure(NSError(
                domain: "GhostMacChrome",
                code: 503,
                userInfo: [NSLocalizedDescriptionKey: "GhostMac Chrome extension is not connected. Load chrome-extension/ in chrome://extensions and ensure it connects to ws://127.0.0.1:\(port)."]
            ))
        }

        let reqId = UUID().uuidString
        let sem = DispatchSemaphore(value: 0)
        lock.lock()
        pending[reqId] = (sem, nil)
        lock.unlock()

        let payload: [String: Any] = [
            "id": reqId,
            "action": action,
            "params": params
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            lock.lock(); pending.removeValue(forKey: reqId); lock.unlock()
            return .failure(NSError(domain: "GhostMacChrome", code: 400, userInfo: [NSLocalizedDescriptionKey: "Failed to encode command"]))
        }

        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "ws-cmd", metadata: [meta])
        conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })

        let waitResult = sem.wait(timeout: .now() + timeout)
        lock.lock()
        let resolved = pending.removeValue(forKey: reqId)?.1
        lock.unlock()

        if waitResult == .timedOut {
            return .failure(NSError(domain: "GhostMacChrome", code: 504, userInfo: [NSLocalizedDescriptionKey: "Chrome extension timed out after \(Int(timeout))s on action '\(action)'."]))
        }
        return resolved ?? .failure(NSError(domain: "GhostMacChrome", code: 500, userInfo: [NSLocalizedDescriptionKey: "Empty response from Chrome extension."]))
    }
}
