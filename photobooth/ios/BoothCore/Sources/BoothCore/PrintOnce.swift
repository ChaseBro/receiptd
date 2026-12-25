import Foundation

// Sending one tap's strip (port of public/print-once.js, same numbers): a key per tap, a time
// limit, and one quiet second try.

/// Give up on one try after this long without progress (s).
public let PRINT_TIMEOUT: Double = 15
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
