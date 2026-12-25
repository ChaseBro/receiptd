import Network
import XCTest
@testable import BoothCore

/// Answers every request with `Stub401.status` and counts the PIN it carried.
final class Stub401: URLProtocol {
    nonisolated(unsafe) static var status = 401
    nonisolated(unsafe) static var pins: [String] = []
    nonisolated(unsafe) static var body = "{}"
    /// Statuses for the next requests, then `status`; 0 = the connection drops.
    nonisolated(unsafe) static var script: [Int] = []
    nonisolated(unsafe) static var keys: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Stub401.pins.append(request.value(forHTTPHeaderField: "x-booth-pin") ?? "")
        if let s = request.httpBodyStream {
            s.open(); var d = Data(), buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { d.append(contentsOf: buf[0..<n]) }
            if let k = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["key"] as? String { Stub401.keys.append(k) }
        }
        let status = Stub401.script.isEmpty ? Stub401.status : Stub401.script.removeFirst()
        if status == 0 { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
        let res = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Stub401.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Upload failures are surfaced (settings: "uploads failing"), and a 401 asks the app to re-check its PIN.
final class ArchiveQueueTests: XCTestCase {
    private func queue() -> (ArchiveQueue, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aq-\(UUID().uuidString)")
        return (ArchiveQueue(root: root), root)
    }
    private func api(pin: String) -> BoothAPI {
        let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [Stub401.self]
        return BoothAPI(server: URL(string: "https://booth.test")!, pin: pin, session: URLSession(configuration: cfg))
    }

    func testDescribe() {
        XCTAssertEqual(ArchiveQueue.describe(0), "network")
        XCTAssertEqual(ArchiveQueue.describe(401), "401 PIN rejected")
        XCTAssertEqual(ArchiveQueue.describe(503), "HTTP 503")
    }

    func testUpload401IsSurfacedAndReported() async throws {
        Stub401.status = 401; Stub401.pins = []
        let (q, root) = queue(); defer { try? FileManager.default.removeItem(at: root) }
        let locked = expectation(description: "onLocked")
        await q.setAPI(api(pin: "1234"))
        await q.setOnLocked { locked.fulfill() }
        await q.enqueue(ArchiveMeta(id: "mwxm0000-00000000"), files: ["orig-1.jpg": Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0])])
        await q.flush()
        await fulfillment(of: [locked], timeout: 5)
        let failure = await q.lastFailure
        XCTAssertEqual(failure, "401 PIN rejected")
        XCTAssertEqual(Stub401.pins, ["1234"], "the upload carried the PIN in use")
        let pending = await q.pending()
        XCTAssertEqual(pending.0, 1, "kept for after the re-unlock, not dropped")
    }

    func testNoPinIsSurfaced() async {
        let (q, root) = queue(); defer { try? FileManager.default.removeItem(at: root) }
        await q.setAPI(api(pin: ""))
        await q.enqueue(ArchiveMeta(id: "mwxm0001-00000000"), files: ["orig-1.jpg": Data(repeating: 1, count: 10)])
        await q.flush()
        let failure = await q.lastFailure
        XCTAssertEqual(failure, "no PIN")
    }

    private let jpg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0])

    /// A 403/404 page or someone else's 200 used to delete the photos; now only the Worker's own answer does.
    func testPhotosStayUntilTheWorkerItselfAnswers() async {
        defer { Stub401.body = "{}" }
        for (status, body, left) in [(403, "<html>", 1), (404, "{}", 1), (200, "<html>", 1), (413, "<html>", 1),
                                     (201, #"{"ok":true}"#, 0), (415, #"{"error":"invalid_content"}"#, 0)] {
            Stub401.status = status; Stub401.body = body; Stub401.script = []
            let (q, root) = queue(); defer { try? FileManager.default.removeItem(at: root) }
            await q.setAPI(api(pin: "1234"))
            await q.enqueue(ArchiveMeta(id: "mwxm0002-00000000"), files: ["orig-1.jpg": jpg])
            await q.flush()
            let n = await q.pending().sessions
            XCTAssertEqual(n, left, "HTTP \(status) \(body)")
        }
    }

    func testAMissingFileDoesntBlockTheRest() async {
        Stub401.status = 201; Stub401.body = #"{"ok":true}"#; Stub401.script = []; defer { Stub401.body = "{}" }
        let (q, root) = queue(); defer { try? FileManager.default.removeItem(at: root) }
        await q.setAPI(api(pin: "1234"))
        await q.enqueue(ArchiveMeta(id: "mwxm0003-00000000"), files: ["orig-1.jpg": jpg, "orig-2.jpg": jpg])
        try? FileManager.default.removeItem(at: root.appendingPathComponent("mwxm0003-00000000/orig-1.jpg"))
        await q.flush()
        let n = await q.pending().sessions
        XCTAssertEqual(n, 0)
    }

    func testPrintAsksOnceMoreWithTheSameKey() async throws {
        let bits = [[UInt8](repeating: 0, count: PRINT_WIDTH * 8)]
        let a = api(pin: "1234")
        Stub401.body = #"{"id":"booth-k-1"}"#; Stub401.status = 201; defer { Stub401.body = "{}"; Stub401.script = [] }
        for first in [0, 503] {
            Stub401.script = [first]; Stub401.keys = []
            let job = try await a.print(bits: bits, height: 8, density: 3, speed: 2, key: "abcdef123456", retryWait: 0)
            XCTAssertEqual(job.id, "booth-k-1"); XCTAssertEqual(Stub401.keys, ["abcdef123456", "abcdef123456"])
        }
        Stub401.script = [400]; Stub401.keys = []
        do { _ = try await a.print(bits: bits, height: 8, density: 3, speed: 2, retryWait: 0); XCTFail("400 is final") } catch {}
        XCTAssertEqual(Stub401.keys.count, 1)
    }
}

/// A server that reads slowly, on this Mac: a big print over bad Wi-Fi.
final class SlowPrintTests: XCTestCase {
    func testASlowUploadThatKeepsMovingIsLeftAloneAndADeadOneIsNot() async throws {
        let body = Data(count: 16_000_000)
        for (dead, stall) in [(false, 3.0), (true, 1.0)] {
            let l = try NWListener(using: .tcp, on: .any), q = DispatchQueue(label: "slow")
            l.newConnectionHandler = { c in
                c.start(queue: q)
                var got = 0
                func more() {
                    c.receive(minimumIncompleteLength: 1, maximumLength: 400_000) { d, _, _, _ in
                        guard let d else { return }
                        got += d.count
                        if got >= body.count { return c.send(content: Data("HTTP/1.1 201 Created\r\nContent-Length: 10\r\n\r\n{\"id\":\"a\"}".utf8), completion: .idempotent) }
                        if dead && got > 1_000_000 { return }
                        q.asyncAfter(deadline: .now() + 0.2) { more() }
                    }
                }
                more()
            }
            let ready = expectation(description: "ready")
            l.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
            l.start(queue: q)
            await fulfillment(of: [ready], timeout: 5)
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(l.port!.rawValue)/api/print")!)
            r.httpMethod = "POST"; r.httpBody = body
            let t0 = Date()
            let res = try? await dataWatched(.shared, r, stall: stall)
            let took = Date().timeIntervalSince(t0)
            if dead { XCTAssertNil(res); XCTAssertLessThan(took, 10) } else { XCTAssertNotNil(res); XCTAssertGreaterThan(took, stall * 1.5, "longer than the limit, and fine") }
            l.cancel()
        }
    }
}
