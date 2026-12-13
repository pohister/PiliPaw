import Darwin
import Foundation
import Network

/// The renderer can ask for the chosen file or one byte range of it. No client URL,
/// request headers other than Range, cookies or credentials reach the origin.
struct DLNARequest {
    let media: URL
    let receiver: IPv4Address
    let path = "/" + UUID().uuidString + "/video.mp4"

    static func mediaAllowed(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(),
            [".bilivideo.com", ".bilivideo.cn", ".bilivideo.net", ".hdslb.com"].contains(where: host.hasSuffix),
            url.user == nil, url.password == nil, url.port == nil || url.port == 443,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return false }
        let privateKeys = Set([
            "sessdata", "access_key", "bili_jct", "csrf", "authorization", "cookie", "access_token",
        ])
        return !(parts.queryItems ?? []).contains { privateKeys.contains($0.name.lowercased()) }
    }

    func allows(_ address: NWEndpoint) -> Bool {
        guard case .hostPort(.ipv4(let remote), _) = address else { return false }
        return remote.rawValue == receiver.rawValue
    }

    func upstream(_ headers: String) -> URLRequest? {
        let rows = headers.components(separatedBy: "\r\n")
        let request = rows[0].components(separatedBy: " ")
        guard request.count == 3, request[1] == path, ["GET", "HEAD"].contains(request[0]),
            ["HTTP/1.0", "HTTP/1.1"].contains(request[2]), Self.mediaAllowed(media)
        else { return nil }
        var req = URLRequest(url: media, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpShouldHandleCookies = false
        req.httpMethod = request[0]
        req.setValue(BiliService.agent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for line in rows.dropFirst() {
            let fields = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if fields[0].lowercased() != "range" { continue }
            guard fields.count == 2, req.value(forHTTPHeaderField: "Range") == nil else { return nil }
            let value = fields[1].trimmingCharacters(in: .whitespaces)
            guard
                value.range(
                    of: #"^bytes=(?:[0-9]{1,19}-[0-9]{0,19}|-[0-9]{1,19})\z"#,
                    options: .regularExpression) != nil
            else { return nil }
            req.setValue(value, forHTTPHeaderField: "Range")
        }
        return req
    }

    /// Only listen on a directly connected LAN interface. Don't bind wildcard,
    /// loopback or a tunnel, even if a renderer advertises a private IP.
    func localAddress() throws -> IPv4Address {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { throw ClientError("无法读取局域网地址") }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = current?.pointee {
            current = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
                let netmask = entry.ifa_netmask
            else { continue }
            func bits(_ pointer: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            }
            let ip = bits(address)
            let mask = bits(netmask)
            let peer = receiver.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            guard mask != 0, ip != peer, ip & mask == peer & mask, peer & ~mask != ~mask else { continue }
            if let result = IPv4Address(withUnsafeBytes(of: ip) { Data($0) }) { return result }
        }
        throw ClientError("中转仅支持与 Mac 位于同一子网的设备")
    }
}

final class DLNARelay: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PiliPlus.DLNA")
    private let target: DLNARequest
    private let dash: CastDASH?
    private let local: IPv4Address
    private let listener: NWListener
    private var pending: CheckedContinuation<String, Error>?
    private var clients = [UUID: DLNAClient]()
    private var stopped = false
    var onFailure: (@Sendable (String) -> Void)?

    init(receiver: Receiver, media: URL, dash: CastDASH? = nil) throws {
        self.dash = dash
        guard let host = receiver.endpoint.host, let ip = IPv4Address(host),
            Receiver.isLAN(host),
            DLNARequest.mediaAllowed(media)
        else { throw ClientError("中转仅支持局域网设备与站内媒体文件") }
        target = DLNARequest(media: media, receiver: ip)
        local = try target.localAddress()
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: .ipv4(local), port: .any)
        listener = try NWListener(using: options)
    }

    func open() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !stopped else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    pending = continuation
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self, !self.stopped else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener.port else {
                                self.finish("无法获取中转端口")
                                return
                            }
                            let host = self.local.rawValue.map { String($0) }.joined(separator: ".")
                            self.pending?.resume(returning: "http://\(host):\(port.rawValue)" + self.target.path)
                            self.pending = nil
                        case .failed(let error), .waiting(let error):
                            self.finish("中转不可用 · \(error.localizedDescription)")
                        case .cancelled: self.finish(nil)
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        guard let self, !self.stopped, self.target.allows(connection.endpoint), self.clients.count < 5
                        else {
                            connection.cancel()
                            return
                        }
                        let key = UUID()
                        let client = DLNAClient(connection, queue: self.queue, target: self.target, dash: self.dash) {
                            [weak self] issue in
                            self?.clients[key] = nil
                            if let issue { self?.onFailure?(issue) }
                        }
                        self.clients[key] = client
                        client.begin()
                    }
                    listener.start(queue: queue)
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    func stop() { queue.async { self.finish(nil) } }
    private func finish(_ error: String?) {
        guard !stopped else { return }
        stopped = true
        if let pending {
            if let error {
                pending.resume(throwing: ClientError(error))
            } else {
                pending.resume(throwing: CancellationError())
            }
            self.pending = nil
        } else if let error {
            onFailure?(error)
        }
        listener.cancel()
        dash?.reader.close()
        for client in Array(clients.values) { client.close() }
    }
    deinit { listener.cancel() }
}

/// Each client and its URLSession delegate share the listener's serial queue.
/// Suspend the download until the outgoing chunk has been accepted by TCP.
private final class DLNAClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue
    let target: DLNARequest
    let report: (String?) -> Void
    let dash: CastDASH?
    var streaming: Task<Void, Never>?
    var session: URLSession?
    var buffer = Data()
    var closed = false

    init(
        _ connection: NWConnection, queue: DispatchQueue, target: DLNARequest, dash: CastDASH?,
        report: @escaping (String?) -> Void
    ) {
        self.dash = dash
        self.connection = connection
        self.queue = queue
        self.target = target
        self.report = report
    }
    func begin() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.session == nil && self?.streaming == nil { self?.close() }
        }
        receive()
    }

    func close(_ message: String? = nil) {
        guard !closed else { return }
        closed = true
        streaming?.cancel()
        streaming = nil
        session?.invalidateAndCancel()
        session = nil
        connection.cancel()
        report(message)
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, finished, error in
            guard let self, !self.closed else { return }
            guard let bytes, !bytes.isEmpty, error == nil else {
                self.close()
                return
            }
            self.buffer.append(bytes)
            guard self.buffer.count <= 16384 else {
                self.close()
                return
            }
            guard let end = self.buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if finished { self.close() } else { self.receive() }
                return
            }
            guard let text = String(data: self.buffer[..<end.lowerBound], encoding: .utf8),
                let request = self.target.upstream(text)
            else {
                self.close()
                return
            }
            if let dash = self.dash {
                self.streaming = Task { [weak self, connection = self.connection] in
                    let message: String?
                    do {
                        try await dash.stream(to: connection, request: request)
                        message = nil
                    } catch is NWError {
                        // A renderer commonly closes the current range on seek.
                        message = nil
                    } catch {
                        message = Task.isCancelled ? nil : "投屏分段中断 · " + error.localizedDescription
                    }
                    self?.queue.async { [weak self] in self?.close(message) }
                }
                return
            }
            let options = URLSessionConfiguration.ephemeral
            options.httpCookieStorage = nil
            options.urlCredentialStorage = nil
            options.urlCache = nil
            let operations = OperationQueue()
            operations.maxConcurrentOperationCount = 1
            operations.underlyingQueue = self.queue
            let session = URLSession(configuration: options, delegate: self, delegateQueue: operations)
            self.session = session
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let reply = response as? HTTPURLResponse, [200, 206, 416].contains(reply.statusCode) else {
            completionHandler(.cancel)
            close("媒体服务器拒绝中转 · HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            return
        }
        let code = reply.statusCode
        let status = code == 206 ? "Partial Content" : code == 416 ? "Range Not Satisfiable" : "OK"
        var headers =
            "HTTP/1.1 \(code) \(status)\r\nConnection: close\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
        for field in ["Content-Length", "Content-Range"] {
            if let value = reply.value(forHTTPHeaderField: field), !value.contains(where: \.isNewline) {
                headers += "\(field): \(value)\r\n"
            }
        }
        connection.send(
            content: Data((headers + "\r\n").utf8),
            completion: .contentProcessed { [weak self] error in
                if error != nil { self?.close() }
            })
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !closed else { return }
        dataTask.suspend()
        connection.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.closed else { return }
                if error != nil { self.close() } else { dataTask.resume() }
            })
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !closed else { return }
        if error != nil {
            close("媒体中转连接已中断")
            return
        }
        connection.send(
            content: nil, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { [weak self] _ in self?.close() })
    }
}
