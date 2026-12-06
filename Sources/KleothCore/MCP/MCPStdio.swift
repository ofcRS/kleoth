import Foundation

/// The stdio transport (meetings-MCP design §6.1): newline-delimited JSON-RPC
/// on stdin/stdout. stdout carries protocol messages only; anything else goes
/// to stderr. Returns at end of input (the client closed the pipe).
public enum MCPStdio {
    public static func run(
        _ server: MCPServer,
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO
    ) {
        // A client that goes away mid-answer must not kill the process with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        var reader = LineReader(fd: input)
        while let line = reader.next() {
            guard let reply = server.handle(line: line) else { continue }
            guard write(reply + "\n", to: output) else { return }
        }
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
/// errors are Objective-C exceptions).
struct LineReader {
    let fd: Int32
    private var buffer: [UInt8] = []
    private var start = 0
    private var finished = false

    init(fd: Int32) { self.fd = fd }

    mutating func next() -> String? {
        while true {
            if let newline = buffer[start...].firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[start..<newline], as: UTF8.self)
                start = newline + 1
                if start > 65_536 {
                    buffer.removeFirst(start)
                    start = 0
                }
                return line
            }
            if finished {
                guard start < buffer.count else { return nil }
                let line = String(decoding: buffer[start...], as: UTF8.self)
                start = buffer.count
                return line
            }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                finished = true
            } else if count == 0 {
                finished = true
            } else {
                buffer.append(contentsOf: chunk[0..<count])
            }
        }
    }
}
