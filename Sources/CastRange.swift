import Foundation
import Network

/// Byte ranges are interpreted against the virtual file, never against arbitrary
/// URLs. Only one contiguous range, including a suffix or open end, is allowed.
struct CastRange {
    let status: Int
    let body: Range<Int>
    let headers: Data

    init(_ range: String?, length: Int) {
        var requested: Range<Int>?
        if let range, range.hasPrefix("bytes=") {
            let sides = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if sides.count == 2 {
                if sides[0].isEmpty, let size = Int(sides[1]), size > 0 {
                    requested = max(0, length - size)..<length
                } else if let start = Int(sides[0]), start >= 0, start < length,
                    let end = sides[1].isEmpty ? length - 1 : Int(sides[1]), end >= start
                {
                    requested = start..<(min(length - 1, end) + 1)
                }
            }
        }
        var line: String
        if range == nil {
            status = 200
            body = 0..<length
            line = "200 OK\r\n"
        } else if let requested {
            status = 206
            body = requested
            line = "206 Partial Content\r\nContent-Range: bytes \(body.lowerBound)-\(body.upperBound-1)/\(length)\r\n"
        } else {
            status = 416
            body = 0..<0
            line = "416 Range Not Satisfiable\r\nContent-Range: bytes */\(length)\r\n"
        }
        let output =
            "HTTP/1.1 " + line
            + "Content-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        headers = Data(output.utf8)
    }
}

/// A dedicated credential-free session. Require exact 206 Content-Range and
/// response length before accepting data, even for metadata reads. The caller
/// chooses from the two exact track URLs at construction time.
final class CastReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Part {
        let range: Range<Int>
        let completion: CheckedContinuation<Data, Error>
        var result = Data()
        var error: ClientError?
        init(_ range: Range<Int>, _ reply: CheckedContinuation<Data, Error>) {
            self.range = range
            self.completion = reply
        }
    }
    private let sources: Set<URL>
    private var session: URLSession!
    private var jobs = [Int: Part]()
    private var stopped = false
    private let lock = NSLock()
    init(video: URL, audio: URL) throws {
        guard DLNARequest.mediaAllowed(video), DLNARequest.mediaAllowed(audio), video != audio else {
            throw ClientError("投屏音画地址无效")
        }
        sources = [video, audio]
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    func close() {
        lock.withLock { stopped = true }
        session.invalidateAndCancel()
    }
    func load(_ url: URL, _ range: Range<Int>) async throws -> Data {
        guard sources.contains(url), range.lowerBound >= 0, range.count > 0, range.count <= 2 * 1024 * 1024 else {
            throw ClientError("投屏分段范围错误")
        }
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue(BiliService.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound-1)", forHTTPHeaderField: "Range")
        let task = try lock.withLock {
            if stopped { throw CancellationError() }
            return session.dataTask(with: request)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    guard !stopped, !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    jobs[task.taskIdentifier] = Part(range, continuation)
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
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
        guard let part = lock.withLock({ jobs[dataTask.taskIdentifier] }) else {
            completionHandler(.cancel)
            return
        }
        let start = "bytes \(part.range.lowerBound)-\(part.range.upperBound-1)/"
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
            let range = http.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix(start),
            http.expectedContentLength < 0 || http.expectedContentLength == part.range.count
        else {
            part.error = ClientError("媒体服务器不支持该范围请求 · HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let part = lock.withLock({ jobs[dataTask.taskIdentifier] }) else { return }
        guard data.count <= part.range.count - part.result.count else {
            part.error = ClientError("媒体服务器返回数据过长")
            dataTask.cancel()
            return
        }
        part.result.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let part = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error = part.error ?? error {
            part.completion.resume(throwing: error)
        } else if part.result.count != part.range.count {
            part.completion.resume(throwing: ClientError("投屏分段不完整"))
        } else {
            part.completion.resume(returning: part.result)
        }
    }
}

final class CastDASH: Sendable {
    let reader: CastReader
    let movie: CastMovie
    let video: URL
    init(video: CastMovie.Source, audio: CastMovie.Source) async throws {
        self.video = video.url
        let origin = try CastReader(video: video.url, audio: audio.url)
        reader = origin
        do {
            async let picture = origin.load(video.url, 0..<video.prefixLength)
            async let sound = origin.load(audio.url, 0..<audio.prefixLength)
            movie = try await CastMovie(video: (video.url, picture), audio: (audio.url, sound))
        } catch {
            origin.close()
            throw error
        }
    }
    deinit { reader.close() }

    func stream(to connection: NWConnection, request: URLRequest) async throws {
        func write(_ bytes: Data?, final: Bool = false) async throws {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                connection.send(
                    content: bytes, contentContext: final ? .finalMessage : .defaultMessage,
                    isComplete: true,
                    completion: .contentProcessed { error in
                        if let error { reply.resume(throwing: error) } else { reply.resume() }
                    })
            }
        }
        let transfer = CastRange(request.value(forHTTPHeaderField: "Range"), length: movie.length)
        try await write(transfer.headers)
        if request.httpMethod != "HEAD" && !transfer.body.isEmpty {
            try await movie.read(transfer.body, load: reader.load) { chunk in try await write(chunk) }
        }
        try await write(nil, final: true)
    }
}
