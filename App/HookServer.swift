import Foundation

/// One hook call from Claude Code, held open until it gets a reply.
final class HookConnection: @unchecked Sendable {
    private let fd: Int32
    private let queue: DispatchQueue
    private let source: DispatchSourceRead
    private var buffer = Data()
    private var delivered = false
    private var finished = false
    /// Called on the main queue if Claude Code goes away before a reply, for example
    /// because the question was answered in the terminal.
    var onClose: (() -> Void)?

    init(fd: Int32, queue: DispatchQueue, onRequest: @escaping (HookConnection, [String: Any], Int32?) -> Void) {
        self.fd = fd
        self.queue = queue
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { close(fd) }
        // The source keeps the connection alive until it is cancelled in finish().
        source.setEventHandler { self.read(onRequest) }
        source.resume()
    }

    private func read(_ onRequest: @escaping (HookConnection, [String: Any], Int32?) -> Void) {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        if n <= 0 {
            let notify = delivered && !finished
            finish()
            if notify { DispatchQueue.main.async { self.onClose?() } }
            return
        }
        guard !delivered else { return }
        buffer.append(contentsOf: chunk[0..<n])
        guard buffer.count < 32_000_000 else { return finish() }
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
        var headers: [String: String] = [:]
        for line in String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? ""), length >= 0 else { return finish() }
        guard buffer.count - end.upperBound >= length else { return }
        let body = buffer[end.upperBound..<(end.upperBound + length)]
        guard var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return finish() }
        delivered = true
        buffer = Data()
        let pid = Int32(headers["x-claude-pid"] ?? "")
        json["entrypoint"] = headers["x-claude-entrypoint"]
        DispatchQueue.main.async { [json] in onRequest(self, json, pid) }
    }

    /// An empty body means "no decision": Claude Code carries on as if the hook weren't there.
    func reply(_ body: Data = Data()) {
        queue.async { [self] in
            guard !finished else { return }
            var out = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            out.append(body)
            out.withUnsafeBytes { _ = Darwin.write(fd, $0.baseAddress!, out.count) }
            finish()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        source.cancel()
        source.setEventHandler {}
    }
}

/// Listens on a Unix socket in a folder only this user can open, so no other account,
/// and no web page, can reach it.
final class HookServer {
    private let queue = DispatchQueue(label: "agentwatch.hooks")
    private var source: DispatchSourceRead?

    func start(path: String, onRequest: @escaping (HookConnection, [String: Any], Int32?) -> Void) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        unlink(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [queue] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                _ = HookConnection(fd: client, queue: queue, onRequest: onRequest)
            }
        }
        source.resume()
        self.source = source
    }
}
