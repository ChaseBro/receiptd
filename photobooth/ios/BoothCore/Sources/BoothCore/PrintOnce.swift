import Foundation

// Sending one tap's strip (port of public/print-once.js, same numbers): a key per tap, a limit on
// time without progress, and one quiet second try.

/// Give up on one try after this long (s) with nothing moving. "Sent" only means handed to the network
/// buffers, so a bigger body gets longer (100 KB/s) to drain: six copies are a megabyte.
public func stallLimit(bytes: Int) -> Double { 15 + Double(bytes) / 100_000 }
public let PRINT_TRIES = 2
public let PRINT_RETRY_WAIT: Double = 1

public func newPrintKey() -> String { (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

/// Worth asking again: no answer at all, or the server's own trouble.
public func printRetryable(_ e: Error) -> Bool {
    switch e as? BoothAPIError {
    case .network: true
    case .http(let status, _): status >= 500
    default: false
    }
}

/// Notes when bytes last moved, either way.
private final class Watch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now
    func touch() { lock.withLock { last = .now } }
    var idle: Duration { lock.withLock { last.duration(to: .now) } }
    func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData n: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { touch() }
}

/// Sends `r`, giving up only after `stall` s without progress (URLRequest's own limit can't tell a slow upload from a dead one).
func dataWatched(_ session: URLSession, _ r: URLRequest, stall: Double) async throws -> (Data, URLResponse) {
    var r = r
    r.timeoutInterval = 600
    let body = r.httpBody ?? Data(), watch = Watch(), req = r
    return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { g in
        g.addTask { try await session.upload(for: req, from: body, delegate: watch) }
        g.addTask {
            while watch.idle < .seconds(stall) { try await Task.sleep(for: .seconds(min(0.25, stall / 4))) }
            throw URLError(.timedOut)
        }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}
