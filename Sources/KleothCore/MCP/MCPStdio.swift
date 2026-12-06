import Foundation

/// The stdio transport (meetings-MCP design §6.1): newline-delimited JSON-RPC
/// on stdin/stdout. stdout carries protocol messages only; anything else goes
/// to stderr. Returns at end of input (the client closed the pipe).
///
/// A line longer than `maxLineBytes` is answered with a parse error (id null)
/// and skipped, never held in memory whole. A request the client cancels
/// (`notifications/cancelled`) before its answer is written gets no answer:
/// the server works one message at a time, so it looks for the cancellation
/// among the lines already received, before the request and again before
/// writing (design §10).
public enum MCPStdio {
    public static func run(
        _ server: MCPServer,
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO,
        maxLineBytes: Int = 8 << 20
    ) {
        // A client that goes away mid-answer must not kill the process with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        var reader = LineReader(fd: input, maxLineBytes: maxLineBytes)
        while let line = reader.next() {
            switch line {
            case .tooLong:
                let refusal = MCPServer.error(
                    id: .null, code: MCPServer.ErrorCode.parse,
                    message: "Parse error: a message longer than \(maxLineBytes) bytes.")
                guard write(refusal.compactString() + "\n", to: output) else { return }
            case .text(let text):
                let id = MCPServer.requestID(inLine: text)
                if let id, cancelled(id, in: reader) { continue }
                guard let reply = server.handle(line: text) else { continue }
                if let id {
                    reader.readAvailable()
                    if cancelled(id, in: reader) { continue }
                }
                guard write(reply + "\n", to: output) else { return }
            }
        }
    }

    /// Whether a line already received cancels request `id`.
    private static func cancelled(_ id: JSONValue, in reader: LineReader) -> Bool {
        let marker = Array("notifications/cancelled".utf8)
        for line in reader.pendingLines() where line.count < 65_536 {
            guard line.withUnsafeBufferPointer({ raw in
                marker.withUnsafeBufferPointer { memmem(raw.baseAddress, raw.count, $0.baseAddress, $0.count) != nil }
            }) else { continue }
            guard let message = try? JSONValue.parse(Data(line)),
                  message["method"]?.stringValue == "notifications/cancelled",
                  let requestID = message["params"]?["requestId"] else { continue }
            if requestID == id { return true }
        }
        return false
    }

    /// Writes all of `text`; false when the other end is gone.
    @discardableResult
    static func write(_ text: String, to fd: Int32) -> Bool {
        var bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeMutableBytes { raw in
                Foundation.write(fd, raw.baseAddress! + offset, raw.count - offset)
            }
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        bytes.removeAll()
        return true
    }

    public static func log(_ message: String) {
        write("kleoth mcp: \(message)\n", to: STDERR_FILENO)
    }
}

/// Lines from a file descriptor, read in blocks (no `FileHandle`, whose
/// errors are Objective-C exceptions). Each byte is looked at once for a
/// line break, and no more than `maxLineBytes` of one line are ever held:
/// past that the line is reported as `.tooLong` and its rest is dropped as
/// it arrives.
struct LineReader {
    static let defaultMaxLineBytes = 8 << 20

    enum Line: Equatable {
        case text(String)
        case tooLong
    }

    let fd: Int32
    let maxLineBytes: Int
    private var buffer: [UInt8] = []
    /// Where the next line starts.
    private var start = 0
    /// Bytes from `start` up to here hold no line break.
    private var scanned = 0
    /// Dropping the rest of a line already reported as too long.
    private var discarding = false
    private var finished = false

    init(fd: Int32, maxLineBytes: Int = LineReader.defaultMaxLineBytes) {
        self.fd = fd
        self.maxLineBytes = max(1, maxLineBytes)
    }

    mutating func next() -> Line? {
        while true {
            if let newline = findNewline() {
                let length = newline - start
                let wasDiscarding = discarding
                let line = wasDiscarding || length > maxLineBytes
                    ? nil : String(decoding: buffer[start..<newline], as: UTF8.self)
                consume(through: newline)
                discarding = false
                if wasDiscarding { continue } // the end of a line already refused
                return line.map(Line.text) ?? .tooLong
            }
            // No line break in what is buffered.
            if discarding {
                consume(through: buffer.count - 1)
            } else if buffer.count - start > maxLineBytes {
                consume(through: buffer.count - 1)
                discarding = true
                return .tooLong
            }
            if finished {
                guard !discarding, start < buffer.count else { return nil }
                let line = String(decoding: buffer[start...], as: UTF8.self)
                consume(through: buffer.count - 1)
                return .text(line)
            }
            fill()
        }
    }

    /// Reads whatever has already arrived, without waiting.
    mutating func readAvailable() {
        guard !finished else { return }
        var request = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&request, 1, 0) > 0 else { return }
        fill() // readable (or closed): this read does not wait
    }

    /// The whole lines received but not yet returned by `next()`.
    func pendingLines() -> [ArraySlice<UInt8>] {
        guard !discarding else { return [] }
        var lines: [ArraySlice<UInt8>] = []
        var lineStart = start
        var index = start
        while index < buffer.count {
            if buffer[index] == 0x0A {
                lines.append(buffer[lineStart..<index])
                lineStart = index + 1
            }
            index += 1
        }
        return lines
    }

    private mutating func findNewline() -> Int? {
        let from = max(start, scanned)
        guard from < buffer.count else { return nil }
        if let newline = buffer[from...].firstIndex(of: 0x0A) { return newline }
        scanned = buffer.count
        return nil
    }

    private mutating func consume(through index: Int) {
        start = index + 1
        scanned = start
        if start >= buffer.count {
            buffer.removeAll(keepingCapacity: buffer.count <= 1 << 20)
            start = 0
            scanned = 0
        } else if start > 65_536 {
            buffer.removeFirst(start)
            start = 0
            scanned = 0
        }
    }

    /// One read: up to 64 KiB more, or the end of input.
    private mutating func fill() {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                finished = true
            } else if count == 0 {
                finished = true
            } else {
                buffer.append(contentsOf: chunk[0..<count])
            }
            return
        }
    }
}
