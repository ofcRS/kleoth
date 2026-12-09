import Foundation
import Testing
@testable import KleothCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct AfterMeetingWebhookTests {
    typealias W = AfterMeetingWebhook
    let t0 = AfterMeetingFixture.start

    @Test func onlyHTTPSOrThisMac() {
        #expect(W.problem(with: "https://hooks.example.test/kleoth") == nil)
        #expect(W.problem(with: "http://localhost:8787/hook") == nil)
        #expect(W.problem(with: "http://127.0.0.1/hook") == nil)
        #expect(W.problem(with: "http://[::1]:9000/") == nil)
        #expect(W.problem(with: "http://hooks.example.test/kleoth") != nil)
        #expect(W.problem(with: "http://localhost.example.test/") != nil)
        #expect(W.problem(with: "ftp://example.test/") != nil)
        #expect(W.problem(with: "file:///tmp/x") != nil)
        #expect(W.problem(with: "not a url") != nil)
        #expect(W.problem(with: "") != nil)
    }

    @Test func signatureIsHMACOfTimestampDotBody() {
        // Vector from `openssl dgst -sha256 -hmac`, not from this code.
        #expect(W.signature(secret: "invented-secret", timestamp: 1_767_261_600, body: Data(#"{"a":1}"#.utf8))
                == "sha256=eee3ad4f36060efc158e8395b924f5cd9ad6d7211e7a3eb1ed8be3af4761c929")
    }

    @Test func statusesMapToDoneRetryAndFailed() {
        #expect(W.outcome(status: 204) == .done("HTTP 204"))
        #expect(W.outcome(status: 503, reply: Data("down for maintenance\n".utf8)) == .transient("HTTP 503: down for maintenance"))
        for status in [408, 425, 429, 500, 599] {
            guard case .transient = W.outcome(status: status) else { Issue.record("\(status)"); continue }
        }
        for status in [301, 302, 400, 401, 403, 404, 410, 422] {
            guard case .permanent = W.outcome(status: status) else { Issue.record("\(status)"); continue }
        }
        guard case .transient = W.outcome(for: URLError(.notConnectedToInternet)) else { Issue.record("offline"); return }
        guard case .transient = W.outcome(for: URLError(.timedOut)) else { Issue.record("timeout"); return }
        guard case .transient = W.outcome(for: URLError(.cannotConnectToHost)) else { Issue.record("refused"); return }
        guard case .permanent = W.outcome(for: URLError(.serverCertificateUntrusted)) else { Issue.record("cert"); return }
    }

    @Test func postsTheSignedSummaryWithoutTheTranscriptByDefault() async throws {
        let transport = MockTransport(outcomes: [.success(Data(), MockTransport.httpResponse(url: URL(string: "https://hooks.example.test/k")!, statusCode: 202))])
        var settings = AfterMeetingSettings()
        settings.webhookURL = " https://hooks.example.test/k "
        settings.webhookSecret = "invented-secret"
        let meeting = AfterMeetingFixture.meeting()
        let outcome = await W.send(meeting, settings: settings, deliveryId: "invented-delivery-id", transport: transport,
                                   now: t0.addingTimeInterval(9))
        #expect(outcome == .done("HTTP 202"))

        let request = try #require(transport.recordedRequests.first)
        let body = try #require(request.httpBody)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://hooks.example.test/k")
        #expect(request.value(forHTTPHeaderField: "X-Kleoth-Event") == "summary.ready")
        #expect(request.value(forHTTPHeaderField: "X-Kleoth-Delivery") == "invented-delivery-id")
        #expect(request.value(forHTTPHeaderField: "X-Kleoth-Timestamp") == "1767261609")
        #expect(request.value(forHTTPHeaderField: "X-Kleoth-Signature")
                == W.signature(secret: "invented-secret", timestamp: 1_767_261_609, body: body))

        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["event"] as? String == "summary.ready")
        #expect(object["transcript_markdown"] == nil)
        let summaryMarkdown = try #require(object["summary_markdown"] as? String)
        #expect(summaryMarkdown.contains("## Action Items") && !summaryMarkdown.contains("## Transcript"))
        let meetingObject = try #require(object["meeting"] as? [String: Any])
        #expect(meetingObject["link"] as? String == "kleoth://meeting/meeting-2026-01-01-100000")
        #expect(meetingObject["transcript"] as? String == "cloud")
        #expect(meetingObject["duration_seconds"] as? Double == 1_234.6)
        let summary = try #require(object["summary"] as? [String: Any])
        #expect((summary["action_items"] as? [[String: Any]])?.count == 3)
        // Never the secret, never anything from Kleoth's settings.
        #expect(!String(decoding: body, as: UTF8.self).contains("invented-secret"))
    }

    @Test func noSecretMeansNoSignatureAndTheTranscriptOnlyWhenAsked() async throws {
        let library = try LibraryFixture()
        defer { library.remove() }
        let dir = try AfterMeetingFixture.folder(in: library)
        try Data("**Sam Invented** [00:00]: Hello there\n".utf8).write(to: dir.appendingPathComponent("transcript.md"))
        let meeting = try AfterMeetingMeeting.load(from: dir)
        let transport = MockTransport(outcomes: [.success(Data(), MockTransport.httpResponse(url: URL(string: "http://localhost/")!, statusCode: 200))])
        var settings = AfterMeetingSettings()
        settings.webhookURL = "http://localhost:8787/hook"
        settings.webhookTranscript = true
        _ = await W.send(meeting, settings: settings, deliveryId: "d", transport: transport, now: t0)
        let request = try #require(transport.recordedRequests.first)
        #expect(request.value(forHTTPHeaderField: "X-Kleoth-Signature") == nil)
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        // Rendered from transcript.json (addresses out), never transcript.md as it lies on disk.
        let rendered = try #require(meeting.shareable.transcript.map(MeetingStore.transcriptLines))
        #expect(!rendered.isEmpty)
        #expect(object["transcript_markdown"] as? String == rendered)
    }

    @Test func aRefusedURLSendsNothing() async {
        let transport = MockTransport(outcomes: [])
        var settings = AfterMeetingSettings()
        settings.webhookURL = "http://hooks.example.test/k"
        let outcome = await W.send(AfterMeetingFixture.meeting(), settings: settings, deliveryId: "d", transport: transport, now: t0)
        guard case .permanent = outcome else { Issue.record("\(outcome)"); return }
        #expect(transport.callCount == 0)
    }

    @Test func noRedirectIsFollowed() async throws {
        // The shared transport answers a 3xx with the 3xx itself: a local
        // listener that redirects to another local port that is never asked.
        let server = try OneShotHTTPServer(response: "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:9/elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        defer { server.stop() }
        var settings = AfterMeetingSettings()
        settings.webhookURL = "http://127.0.0.1:\(server.port)/hook"
        let outcome = await W.send(AfterMeetingFixture.meeting(), settings: settings, deliveryId: "d",
                                   transport: W.transport, now: t0)
        #expect(outcome == .permanent("HTTP 307: redirects are not followed"))
        #expect(server.requestHead().hasPrefix("POST /hook HTTP/1.1"))
    }
}

/// A one-connection HTTP listener on 127.0.0.1 that answers with a fixed
/// response; for the redirect test only.
final class OneShotHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let socket: Int32
    private let lock = NSLock()
    private var head = ""
    private let done = DispatchSemaphore(value: 0)

    init(response: String) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 1) == 0 else { close(fd); throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        socket = fd
        port = UInt16(bigEndian: address.sin_port)
        let socket = fd
        Thread.detachNewThread { [self] in
            let client = accept(socket, nil, nil)
            guard client >= 0 else { done.signal(); return }
            // A client that stops reading part-way (a capped reply) must not SIGPIPE the test run.
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var buffer = [UInt8](repeating: 0, count: 65_536)
            var received = Data()
            while !(String(decoding: received, as: UTF8.self).contains("\r\n\r\n")) {
                let count = read(client, &buffer, buffer.count)
                if count <= 0 { break }
                received.append(contentsOf: buffer[0..<count])
            }
            lock.withLock { head = String(decoding: received, as: UTF8.self) }
            _ = response.withCString { write(client, $0, strlen($0)) }
            close(client)
            done.signal()
        }
    }

    func requestHead() -> String {
        _ = done.wait(timeout: .now() + 30)    // a hang guard only
        return lock.withLock { head }
    }

    func stop() { close(socket) }
}
