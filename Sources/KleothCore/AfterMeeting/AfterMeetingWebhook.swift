import CryptoKit
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Action D — one signed JSON POST to the user's URL (design §8).
public enum AfterMeetingWebhook {
    public static let eventName = "summary.ready"
    public static let formatVersion = 1
    public static let requestTimeout: TimeInterval = 30

    // MARK: - The URL

    /// Why `text` is not a URL Kleoth posts to; nil when it is `https://…`, or
    /// `http://` to this Mac (`localhost`, `127.0.0.1`, `[::1]`).
    public static func problem(with text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "No webhook URL is set: enter one in Settings → After a Meeting." }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else {
            return "The webhook URL isn't a URL."
        }
        switch scheme {
        case "https":
            return nil
        case "http" where ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()):
            return nil
        default:
            return "The webhook URL must start with https:// (http:// only to this Mac: localhost)."
        }
    }

    // MARK: - The request

    /// The most of a receiver's reply that is read: its status line and
    /// headers are what count; one short line of the body is kept on failure.
    public static let replyLimit = 4_096

    /// The JSON body (sorted keys): meeting facts, the structured summary,
    /// the summary as Markdown without the transcript, and the transcript's
    /// Markdown only when asked. No audio, cost, calendar ids, notes or
    /// addresses (``AfterMeetingMeeting/shareable``).
    public static func body(_ meeting: AfterMeetingMeeting, includeTranscript: Bool, deliveryId: String) throws -> Data {
        func orNull(_ value: Any?) -> Any { value ?? NSNull() }
        let meeting = meeting.shareable
        let summary = meeting.summary
        var object: [String: Any] = [
            "event": eventName,
            "version": formatVersion,
            "delivery": deliveryId,
            "meeting": [
                "id": meeting.id,
                "title": meeting.title,
                "date": meeting.date,
                "started_at": orNull(meeting.startedAtText),
                "duration_seconds": orNull(meeting.durationSeconds.map { ($0 * 10).rounded() / 10 }),
                "participants": meeting.participants,
                "language": orNull(meeting.languageCode),
                "transcript": orNull(meeting.transcriptTier.map { TranscriptTier.isSOTA($0) ? "cloud" : "on-device" }),
                "link": meeting.link,
            ] as [String: Any],
            "summary": [
                "title": orNull(summary.title),
                "tldr": summary.tldr,
                "overview": orNull(summary.overview),
                "action_items": summary.actionItems.map {
                    ["owner": $0.owner, "task": $0.task, "due": orNull($0.due)] as [String: Any]
                },
                "per_speaker_highlights": summary.perSpeakerHighlights.map {
                    ["speaker": $0.speaker, "highlights": $0.highlights] as [String: Any]
                },
            ] as [String: Any],
        ]
        var metadata = meeting.metadata
        metadata.title = meeting.title
        object["summary_markdown"] = MarkdownRenderer.render(
            summary: summary, transcript: meeting.transcript ?? Transcript(utterances: []),
            metadata: metadata, includeTranscript: false)
        if includeTranscript {
            // Rendered from the shareable transcript, as `transcript.md` lays it out.
            object["transcript_markdown"] = orNull(meeting.transcript.map(MeetingStore.transcriptLines))
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// `sha256=<hex HMAC-SHA256(secret, "<timestamp>.<body>")>`.
    public static func signature(secret: String, timestamp: Int, body: Data) -> String {
        var message = Data("\(timestamp).".utf8)
        message.append(body)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(secret.utf8)))
        return "sha256=" + code.map { String(format: "%02x", $0) }.joined()
    }

    /// The POST, with the event, delivery, timestamp and (with a secret) signature headers.
    public static func request(to url: URL, body: Data, secret: String, deliveryId: String, now: Date) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = body
        let timestamp = Int(now.timeIntervalSince1970)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Kleoth", forHTTPHeaderField: "User-Agent")
        request.setValue(eventName, forHTTPHeaderField: "X-Kleoth-Event")
        request.setValue(deliveryId, forHTTPHeaderField: "X-Kleoth-Delivery")
        request.setValue(String(timestamp), forHTTPHeaderField: "X-Kleoth-Timestamp")
        if !secret.isEmpty {
            request.setValue(signature(secret: secret, timestamp: timestamp, body: body), forHTTPHeaderField: "X-Kleoth-Signature")
        }
        return request
    }

    // MARK: - The answer

    /// 2xx done; 408, 425, 429, 5xx later (after `Retry-After` when the
    /// receiver sends one); anything else (3xx included: redirects are not
    /// followed) failed. A failure keeps one short, scrubbed line of the
    /// receiver's reply (review item 6); a success keeps only the status.
    public static func outcome(status: Int, reply: Data = Data(), retryAfter: String? = nil, now: Date = Date()) -> AfterMeetingOutcome {
        let said = AfterMeetingText.scrubbedLastLine(of: String(decoding: reply.prefix(replyLimit), as: UTF8.self), limit: 80)
            .map { ": \($0)" } ?? ""
        switch status {
        case 200..<300: return .done("HTTP \(status)")
        case 408, 425, 429, 500..<600:
            return .transient("HTTP \(status)\(said)", retryAfter: retryAfterSeconds(retryAfter, now: now))
        case 300..<400: return .permanent("HTTP \(status): redirects are not followed")
        default: return .permanent("HTTP \(status)\(said)")
        }
    }

    /// `Retry-After` as seconds from `now`: delta-seconds or an HTTP date;
    /// nil when absent, unreadable or not in the future.
    public static func retryAfterSeconds(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Int(value) { return seconds > 0 ? TimeInterval(seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        let seconds = date.timeIntervalSince(now)
        return seconds > 0 ? seconds : nil
    }

    /// A request that got no answer: a broken certificate or a bad URL fails,
    /// anything else on the way (offline, a timeout, a refused connection) is
    /// tried again later.
    public static func outcome(for error: any Error) -> AfterMeetingOutcome {
        if error is CancellationError { return .transient("Stopped before it was answered.") }
        guard let urlError = error as? URLError else {
            return .permanent("Couldn't send: \(error.localizedDescription)")
        }
        switch urlError.code {
        case .badURL, .unsupportedURL, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .permanent("Couldn't send: \(urlError.localizedDescription)")
        case .timedOut:
            return .transient("No answer within \(Int(requestTimeout)) s.")
        default:
            return .transient("Couldn't reach the webhook: \(urlError.localizedDescription)")
        }
    }

    /// Posts `meeting` once as delivery `deliveryId` (a round's UUID: the
    /// same for its retries, new for every round) and says what came of it.
    /// Never throws.
    public static func send(
        _ meeting: AfterMeetingMeeting, settings: AfterMeetingSettings, deliveryId: String,
        transport: any HTTPTransport, now: Date
    ) async -> AfterMeetingOutcome {
        if let problem = problem(with: settings.webhookURL) { return .permanent(problem) }
        guard let url = URL(string: settings.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .permanent("The webhook URL isn't a URL.")
        }
        let data: Data
        do {
            data = try body(meeting, includeTranscript: settings.webhookTranscript, deliveryId: deliveryId)
        } catch {
            return .permanent("Couldn't build the webhook's body: \(error.localizedDescription)")
        }
        do {
            let (reply, response) = try await transport.data(
                for: request(to: url, body: data, secret: settings.webhookSecret, deliveryId: deliveryId, now: now))
            guard let http = response as? HTTPURLResponse else { return .transient("No HTTP answer.") }
            return outcome(status: http.statusCode, reply: reply,
                           retryAfter: http.value(forHTTPHeaderField: "Retry-After"), now: now)
        } catch {
            return outcome(for: error)
        }
    }

    /// Its own session: ephemeral (no cookies or cache), never waiting for
    /// connectivity (the default transport would wait forever with no server:
    /// CLAUDE.md), never following a redirect, and reading at most
    /// ``replyLimit`` bytes of a reply (review item 7).
    public static let transport = CappedTransport(session: {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout * 2
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }(), limit: replyLimit)

    /// A `URLSession` transport that stops reading a reply after `limit`
    /// bytes and cancels the rest: a receiver cannot fill Kleoth's memory.
    public struct CappedTransport: HTTPTransport {
        public let session: URLSession
        public let limit: Int

        public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
            bytes.task.cancel()
            return (data, response)
        }

        public func upload(for request: URLRequest, fromFile fileURL: URL) async throws -> (Data, URLResponse) {
            var request = request
            request.httpBody = try Data(contentsOf: fileURL)
            return try await data(for: request)
        }
    }

    /// Refuses every redirect: the 3xx itself comes back as the answer.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
