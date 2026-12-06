import Foundation

/// A Model Context Protocol server's JSON-RPC side, transport-free
/// (meetings-MCP design §6): one message in, at most one message out.
///
/// It speaks both eras:
/// - **modern** (2026-07-28, stateless): every request names its version in
///   `params._meta["io.modelcontextprotocol/protocolVersion"]`; `server/discover`
///   says what the server supports; results carry `resultType`.
/// - **legacy** (2025-11-25 and earlier): one `initialize` handshake picks the
///   version for the rest of the connection.
///
/// JSON-RPC details (design §10): an id is a string or a number, never null
/// (a null id is an Invalid Request, answered with id null); a numeric id
/// goes back exactly as it was written, digit for digit, however long; a
/// batch (a JSON array of messages) is taken only in a session that settled
/// on 2025-03-26 or 2024-11-05 (2025-06-18 removed batches).
///
/// Not thread-safe: a transport feeds it one message at a time.
public final class MCPServer {
    /// Every version this server speaks, newest first.
    public static let supportedVersions = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// The versions that carry their version per request (no `initialize`).
    public static let statelessVersions: Set<String> = ["2026-07-28"]
    /// What `initialize` answers when the client asks for a version this server lacks.
    public static let latestHandshakeVersion = "2025-11-25"
    /// The versions whose sessions may send a JSON-RPC batch.
    public static let batchVersions: Set<String> = ["2025-03-26", "2024-11-05"]

    enum MetaKey {
        static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
        static let clientCapabilities = "io.modelcontextprotocol/clientCapabilities"
        static let serverInfo = "io.modelcontextprotocol/serverInfo"
    }

    enum ErrorCode {
        static let parse = -32700
        static let invalidRequest = -32600
        static let methodNotFound = -32601
        static let invalidParams = -32602
        static let internalError = -32603
        static let unsupportedProtocolVersion = -32022
    }

    public let name: String
    public let version: String
    public let instructions: String
    public let tools: [MCPTool]

    /// The version `initialize` settled on (legacy era); nil before it.
    public private(set) var sessionVersion: String?

    public init(name: String, version: String, instructions: String, tools: [MCPTool]) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
    }

    // MARK: Messages

    /// Handles one line (one JSON-RPC message or, in a 2025-03-26 or
    /// 2024-11-05 session, a batch); returns the line to send back, or nil
    /// when nothing is owed (a notification, a response).
    public func handle(line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let bytes = Array(trimmed.utf8)
        guard let message = try? JSONValue.parse(Data(bytes)) else {
            return Self.error(id: .null, code: ErrorCode.parse, message: "Parse error: not JSON.").compactString()
        }
        let rawIDs = RawJSONIDs.scan(bytes)
        if case .array(let batch) = message {
            guard let sessionVersion, Self.batchVersions.contains(sessionVersion) else {
                return Self.error(
                    id: .null, code: ErrorCode.invalidRequest,
                    message: "Batches are not part of this protocol version: send one message per line."
                ).compactString()
            }
            guard !batch.isEmpty else {
                return Self.error(id: .null, code: ErrorCode.invalidRequest, message: "Empty batch.").compactString()
            }
            let replies = batch.enumerated().compactMap { index, element -> String? in
                handle(message: element).map { Self.encode($0, rawID: index < rawIDs.count ? rawIDs[index] : nil) }
            }
            return replies.isEmpty ? nil : "[" + replies.joined(separator: ",") + "]"
        }
        return handle(message: message).map { Self.encode($0, rawID: rawIDs.first ?? nil) }
    }

    /// The id of the request on `line` (nil for a notification, a response,
    /// a batch or anything unreadable), read without parsing the whole line.
    public static func requestID(inLine line: String) -> JSONValue? {
        let bytes = Array(line.utf8)
        guard let first = bytes.first(where: { !RawJSONIDs.isSpace($0) }), first == UInt8(ascii: "{"),
              let token = RawJSONIDs.scan(bytes).first ?? nil,
              let id = try? JSONValue.parse(Data(token.utf8)), id != .null else { return nil }
        return id
    }

    /// `reply` as one line, its id written exactly as the request wrote it.
    static func encode(_ reply: JSONValue, rawID: String?) -> String {
        guard let rawID, case .object(var object) = reply, let id = object["id"], RawJSONIDs.token(rawID, writes: id) else {
            return reply.compactString()
        }
        object["id"] = nil
        let rest = JSONValue.object(object).compactString() // `{"jsonrpc":…}`: never empty
        return "{\"id\":\(rawID)," + rest.dropFirst()
    }

    /// One message: a request gets a response, anything else gets nothing
    /// (or an Invalid Request error when it is not a message at all).
    public func handle(message: JSONValue) -> JSONValue? {
        guard case .object(let object) = message else {
            return Self.error(id: .null, code: ErrorCode.invalidRequest, message: "A message is a JSON object.")
        }
        let id = object["id"]
        guard let method = object["method"]?.stringValue else {
            // A response to us (we never ask), or garbage.
            if object["result"] != nil || object["error"] != nil { return nil }
            return Self.error(id: id.flatMap(Self.validID) ?? .null, code: ErrorCode.invalidRequest, message: "No method.")
        }
        guard let id else { return nil } // a notification: initialized, cancelled, …
        guard Self.validID(id) != nil else {
            return Self.error(id: .null, code: ErrorCode.invalidRequest, message: "The id must be a string or a number (never null).")
        }
        let params = object["params"]?.objectValue ?? [:]
        do {
            let result = try respond(method: method, params: params)
            return ["jsonrpc": "2.0", "id": id, "result": .object(result)]
        } catch let failure as Failure {
            return Self.error(id: id, code: failure.code, message: failure.message, data: failure.data)
        } catch {
            return Self.error(id: id, code: ErrorCode.internalError, message: "Internal error.")
        }
    }

    /// A string or a number; nil for anything else (null included).
    static func validID(_ id: JSONValue) -> JSONValue? {
        switch id {
        case .string, .int, .double: return id
        default: return nil
        }
    }

    struct Failure: Error {
        var code: Int
        var message: String
        var data: JSONValue? = nil
    }

    private func respond(method: String, params: [String: JSONValue]) throws -> [String: JSONValue] {
        let meta = params["_meta"]?.objectValue
        let requested = meta?[MetaKey.protocolVersion]?.stringValue
        if let requested, !Self.supportedVersions.contains(requested) {
            throw Failure(
                code: ErrorCode.unsupportedProtocolVersion,
                message: "Unsupported protocol version",
                data: ["supported": .array(Self.supportedVersions.map(JSONValue.string)), "requested": .string(requested)])
        }
        // A request in a stateless version says what the client can do, every time.
        if let requested, Self.statelessVersions.contains(requested), meta?[MetaKey.clientCapabilities]?.objectValue == nil {
            throw Failure(
                code: ErrorCode.invalidParams,
                message: "params._meta[\"\(MetaKey.clientCapabilities)\"] must be an object (empty if the client offers nothing).")
        }

        switch method {
        case "initialize":
            return initialize(params)
        case "ping":
            return finish([:], version: requested ?? sessionVersion)
        case "server/discover":
            guard let requested else {
                throw Failure(
                    code: ErrorCode.invalidParams,
                    message: "server/discover takes params._meta with \"\(MetaKey.protocolVersion)\" and \"\(MetaKey.clientCapabilities)\".",
                    data: ["supported": .array(Self.supportedVersions.map(JSONValue.string))])
            }
            return finish(discover(), version: requested, cacheable: true)
        default:
            break
        }

        // Everything else needs a version: its own, or the handshake's.
        guard let version = requested ?? sessionVersion else {
            throw Failure(
                code: ErrorCode.invalidParams,
                message: "No protocol version: send initialize first, or name one in params._meta[\"\(MetaKey.protocolVersion)\"].",
                data: ["supported": .array(Self.supportedVersions.map(JSONValue.string))])
        }
        switch method {
        case "tools/list":
            return finish(["tools": .array(tools.map { $0.definition(for: version) })], version: version, cacheable: true)
        case "tools/call":
            return finish(try call(params, version: version), version: version)
        case "resources/list":
            return finish(["resources": []], version: version, cacheable: true)
        case "resources/templates/list":
            return finish(["resourceTemplates": []], version: version, cacheable: true)
        case "prompts/list":
            return finish(["prompts": []], version: version, cacheable: true)
        default:
            throw Failure(code: ErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    // MARK: Lifecycle

    private func initialize(_ params: [String: JSONValue]) -> [String: JSONValue] {
        let asked = params["protocolVersion"]?.stringValue
        let version: String
        if let asked, Self.supportedVersions.contains(asked), !Self.statelessVersions.contains(asked) {
            version = asked
        } else {
            version = Self.latestHandshakeVersion
        }
        sessionVersion = version
        return [
            "protocolVersion": .string(version),
            "capabilities": capabilities,
            "serverInfo": serverInfo,
            "instructions": .string(instructions),
        ]
    }

    private func discover() -> [String: JSONValue] {
        [
            "supportedVersions": .array(Self.supportedVersions.map(JSONValue.string)),
            "capabilities": capabilities,
            "instructions": .string(instructions),
        ]
    }

    private var capabilities: JSONValue { ["tools": ["listChanged": false]] }

    private var serverInfo: JSONValue { ["name": .string(name), "version": .string(version)] }

    /// Adds what a modern result carries: `resultType`, the server in `_meta`,
    /// and cache hints on lists.
    private func finish(_ result: [String: JSONValue], version: String?, cacheable: Bool = false) -> [String: JSONValue] {
        guard let version, Self.statelessVersions.contains(version) else { return result }
        var modern = result
        modern["resultType"] = "complete"
        var meta = modern["_meta"]?.objectValue ?? [:]
        meta[MetaKey.serverInfo] = serverInfo
        modern["_meta"] = .object(meta)
        if cacheable {
            // The tool list changes only with a new binary.
            modern["ttlMs"] = 3_600_000
            modern["cacheScope"] = "private"
        }
        return modern
    }

    // MARK: Tools

    private func call(_ params: [String: JSONValue], version: String) throws -> [String: JSONValue] {
        guard let name = params["name"]?.stringValue else {
            throw Failure(code: ErrorCode.invalidParams, message: "tools/call needs a tool name.")
        }
        guard let tool = tools.first(where: { $0.name == name }) else {
            throw Failure(code: ErrorCode.invalidParams, message: "Unknown tool: \(name)")
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null?: arguments = [:]
        case .object(let object)?: arguments = object
        default:
            return Self.toolResult(.failure("The arguments must be a JSON object."), version: version)
        }
        let outcome: MCPToolOutcome
        do {
            outcome = .success(try tool.run(MCPArguments(arguments)))
        } catch let error as MCPToolError {
            outcome = .failure(error.message)
        } catch {
            outcome = .failure("The tool failed: \(error.localizedDescription)")
        }
        return Self.toolResult(outcome, version: version)
    }

    /// A tool's answer: its JSON as one text block, in every version. No
    /// `outputSchema` is declared, so `structuredContent` is optional, and
    /// sending it too would carry every answer twice (design §10).
    static func toolResult(_ outcome: MCPToolOutcome, version: String) -> [String: JSONValue] {
        switch outcome {
        case .success(let value):
            return [
                "content": [["type": "text", "text": .string(value.compactString())]],
                "isError": false,
            ]
        case .failure(let message):
            return ["content": [["type": "text", "text": .string(message)]], "isError": true]
        }
    }

    static func error(id: JSONValue, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": .object(error)]
    }
}

// MARK: - Tools

enum MCPToolOutcome {
    case success(JSONValue)
    case failure(String)
}

/// One tool: its name, description, input schema and what it does.
public struct MCPTool: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var inputSchema: JSONValue
    public var run: @Sendable (MCPArguments) throws -> JSONValue

    public init(
        name: String, title: String, description: String, inputSchema: JSONValue,
        run: @escaping @Sendable (MCPArguments) throws -> JSONValue
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.run = run
    }

    /// The `tools/list` entry; `title` and `annotations` exist from 2025-03-26 / 2025-06-18.
    func definition(for version: String) -> JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ]
        if version >= "2025-03-26" {
            object["annotations"] = [
                "title": .string(title),
                "readOnlyHint": true,
                "destructiveHint": false,
                "idempotentHint": true,
                "openWorldHint": false,
            ]
        }
        if version >= "2025-06-18" { object["title"] = .string(title) }
        return .object(object)
    }
}

/// A tool's failure the model can act on ("no meeting matches …"): sent back
/// as `isError: true`, not as a protocol error.
public struct MCPToolError: Error, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// A tool call's arguments, read with checks that fail as tool errors.
public struct MCPArguments: Sendable {
    public let values: [String: JSONValue]

    public init(_ values: [String: JSONValue]) { self.values = values }

    public func string(_ key: String) throws -> String? {
        switch values[key] {
        case nil, .null?: return nil
        case .string(let text)?:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        default: throw MCPToolError("\(key) must be a string.")
        }
    }

    public func requiredString(_ key: String) throws -> String {
        guard let value = try string(key) else { throw MCPToolError("\(key) is required.") }
        return value
    }

    /// An integer clamped to `range`, or `defaultValue` when absent.
    public func int(_ key: String, default defaultValue: Int, range: ClosedRange<Int>) throws -> Int {
        switch values[key] {
        case nil, .null?: return defaultValue
        case let value?:
            guard let number = value.intValue ?? (value.stringValue.flatMap { Int($0) }) else {
                throw MCPToolError("\(key) must be a whole number.")
            }
            return min(max(number, range.lowerBound), range.upperBound)
        }
    }

    public func double(_ key: String) throws -> Double? {
        switch values[key] {
        case nil, .null?: return nil
        case let value?:
            guard let number = value.doubleValue ?? (value.stringValue.flatMap { Double($0) }), number.isFinite else {
                throw MCPToolError("\(key) must be a number.")
            }
            return number
        }
    }

    /// A date bound: `yyyy-MM-dd` or ISO 8601.
    public func date(_ key: String, endOfDay: Bool) throws -> Date? {
        guard let text = try string(key) else { return nil }
        guard let date = MeetingFilter.parseBound(text, endOfDay: endOfDay) else {
            throw MCPToolError("\(key) must be a day (2026-12-04) or an ISO 8601 date and time.")
        }
        return date
    }

    /// Names this tool does not take (a typo the model should hear about).
    public func unknownKeys(allowed: Set<String>) -> [String] {
        values.keys.filter { !allowed.contains($0) }.sorted()
    }
}
