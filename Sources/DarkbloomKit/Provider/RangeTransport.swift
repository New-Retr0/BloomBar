import Foundation

/// The two things the fast downloader needs from the network, behind a protocol so tests run against an in-memory
/// server and the app against `URLSessionRangeTransport`.
public protocol RangeTransport: Sendable {
    /// A small document (catalog, manifest). Fails if it is larger than `maxBytes`.
    func get(_ url: URL, maxBytes: Int) async throws -> Data
    /// Streams bytes `[start, end)` of `url` to `onChunk`, in order. Must fail unless the server answers exactly that
    /// range (a `200` that ignores `Range` would otherwise be appended at the wrong offset) and delivers every byte.
    func stream(_ url: URL, from start: Int64, to end: Int64, onChunk: @escaping @Sendable (Data) throws -> Void) async throws
}

public final class URLSessionRangeTransport: RangeTransport, @unchecked Sendable {
    public init() {}

    // Follow no redirects. A different host must never receive an approved request.
    private func makeSession(delegate: URLSessionDelegate = CDNDelegate()) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45          // no bytes for 45 s = a dead connection
        config.timeoutIntervalForResource = 6 * 3600
        config.waitsForConnectivity = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["Accept-Encoding": "identity", "User-Agent": "BloomBar"]
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    static func failure(for status: Int) -> FastDownloadError {
        let message = "Download server returned HTTP \(status)."
        switch status {
        case 408, 425, 429, 500...599: return .network(message)
        default: return .unsupported(message)
        }
    }

    public func get(_ url: URL, maxBytes: Int) async throws -> Data {
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else {
                throw FastDownloadError.network("\(url.lastPathComponent): unexpected response")
            }
            guard http.statusCode == 200 else { throw Self.failure(for: http.statusCode) }
            guard data.count <= maxBytes else { throw FastDownloadError.integrity("\(url.lastPathComponent) is unexpectedly large") }
            return data
        } catch let error as FastDownloadError { throw error }
        catch is CancellationError { throw FastDownloadError.cancelled }
        catch let error as URLError where error.code == .cancelled { throw FastDownloadError.cancelled }
        catch { throw FastDownloadError.network(error.localizedDescription) }
    }

    public func stream(_ url: URL, from start: Int64, to end: Int64,
                       onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        guard end > start else { return }
        let delegate = RangeStreamDelegate(start: start, end: end, onChunk: onChunk)
        let session = makeSession(delegate: delegate)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(end - 1)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if delegate.begin(continuation) { task.resume() }
                else { continuation.resume(throwing: FastDownloadError.cancelled) }
            }
        } onCancel: {
            delegate.markCancelled()
            task.cancel()
        }
    }
}

private class CDNDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class RangeStreamDelegate: CDNDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let start: Int64, end: Int64
    private let onChunk: @Sendable (Data) throws -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var cancelled = false
    private var received: Int64 = 0

    init(start: Int64, end: Int64, onChunk: @escaping @Sendable (Data) throws -> Void) {
        self.start = start; self.end = end; self.onChunk = onChunk
    }

    // Cancellation can finish the URL task before the continuation is installed.
    func begin(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            self.continuation = continuation
            return true
        }
    }
    func markCancelled() { lock.withLock { cancelled = true } }

    private func fail(_ error: Error, task: URLSessionTask) {
        lock.withLock { if failure == nil { failure = error } }
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            fail(FastDownloadError.network("not an HTTP response"), task: dataTask); completionHandler(.cancel); return
        }
        guard http.statusCode == 206 else {
            fail(URLSessionRangeTransport.failure(for: http.statusCode), task: dataTask)
            completionHandler(.cancel); return
        }
        // "bytes 100-199/1000": the first byte we get must be the one we asked for.
        let header = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        let prefix = "bytes \(start)-\(end - 1)/"
        let total = header.dropFirst(prefix.count)
        guard header.hasPrefix(prefix), total == "*" || (Int64(total) ?? 0) >= end else {
            fail(FastDownloadError.integrity("server returned the wrong byte range (\(header))"), task: dataTask)
            completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let total: Int64 = lock.withLock { received += Int64(data.count); return received }
        guard total <= end - start else {
            fail(FastDownloadError.integrity("server sent more bytes than requested"), task: dataTask); return
        }
        do { try onChunk(data) } catch { fail(error, task: dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, failure, cancelled, received) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, Error?, Bool, Int64) in
            let c = self.continuation; self.continuation = nil
            return (c, self.failure, self.cancelled, self.received)
        }
        if let failure { continuation?.resume(throwing: failure); return }
        if cancelled { continuation?.resume(throwing: FastDownloadError.cancelled); return }
        if let error { continuation?.resume(throwing: FastDownloadError.network(error.localizedDescription)); return }
        if received != end - start {
            continuation?.resume(throwing: FastDownloadError.network("connection closed after \(received) of \(end - start) bytes")); return
        }
        continuation?.resume()
    }
}
