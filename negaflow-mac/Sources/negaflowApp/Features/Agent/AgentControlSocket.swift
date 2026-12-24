import Darwin
import Foundation

/// 에이전트 플러그인이 붙는 통로. 사용자 폴더 안의 Unix 소켓이고 같은 사용자만 받는다.
/// 한 줄에 JSON 하나를 주고받는다.
final class AgentControlSocket: @unchecked Sendable {
    typealias Receive = @Sendable (AgentConnection, Data) -> Void
    typealias Close = @Sendable (AgentConnection) -> Void

    static let maximumMessageBytes = 16 * 1_024 * 1_024

    private let path: String
    private let receive: Receive
    private let closed: Close
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var connections: [ObjectIdentifier: AgentConnection] = [:]

    init(path: String, receive: @escaping Receive, closed: @escaping Close) {
        self.path = path
        self.receive = receive
        self.closed = closed
    }

    /// 소켓 주소는 104바이트를 넘을 수 없다. 사용자 이름이 길면 사용자 전용 임시 폴더를 쓴다.
    static func defaultPath() -> String {
        if let override = ProcessInfo.processInfo.environment["NEGAFLOW_AGENT_SOCKET"], !override.isEmpty {
            return override
        }
        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let preferred = home?.appendingPathComponent("negaflow/Agent/control.sock").path
        if let preferred, preferred.utf8.count < 104 { return preferred }
        return FileManager.default.temporaryDirectory.appendingPathComponent("negaflow-agent.sock").path
    }

    func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        unlink(path)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        lock.withLock { listener = descriptor }
        Thread.detachNewThread { [weak self] in self?.acceptConnections(descriptor) }
    }

    func stop() {
        let (descriptor, open) = lock.withLock { () -> (Int32, [AgentConnection]) in
            defer { listener = -1; connections.removeAll() }
            return (listener, Array(connections.values))
        }
        guard descriptor >= 0 else { return }
        shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        unlink(path)
        open.forEach { $0.close() }
    }

    private func acceptConnections(_ descriptor: Int32) {
        while true {
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            var user: uid_t = 0
            var group: gid_t = 0
            guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                Darwin.close(client)
                continue
            }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let connection = AgentConnection(descriptor: client)
            let accepted = lock.withLock { () -> Bool in
                guard listener == descriptor else { return false }
                connections[ObjectIdentifier(connection)] = connection
                return true
            }
            guard accepted else { connection.finish(); return }
            Thread.detachNewThread { [weak self] in self?.read(connection) }
        }
    }

    private func read(_ connection: AgentConnection) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(connection.descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            pending.append(contentsOf: chunk[0..<count])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<newline])
                pending = Data(pending[pending.index(after: newline)...])
                if !line.isEmpty { receive(connection, line) }
            }
            if pending.count > Self.maximumMessageBytes { break }
        }
        lock.withLock { _ = connections.removeValue(forKey: ObjectIdentifier(connection)) }
        connection.finish()
        closed(connection)
    }
}

final class AgentConnection: @unchecked Sendable {
    let descriptor: Int32
    private let lock = NSLock()
    private var isOpen = true

    init(descriptor: Int32) { self.descriptor = descriptor }

    func send(_ message: AgentJSON) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(message) else { return }
        data.append(0x0A)
        lock.withLock {
            guard isOpen else { return }
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else { return }
                    offset += written
                }
            }
        }
    }

    /// 읽는 스레드를 깨워 끝내게 한다. 번호는 그 스레드가 놓는다. 여기서 닫으면 다른 파일이 같은 번호를 받을 수 있다.
    func close() {
        lock.withLock {
            guard isOpen else { return }
            isOpen = false
            shutdown(descriptor, SHUT_RDWR)
        }
    }

    fileprivate func finish() {
        lock.withLock {
            isOpen = false
            Darwin.close(descriptor)
        }
    }
}
