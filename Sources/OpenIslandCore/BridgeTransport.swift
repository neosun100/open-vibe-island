import Darwin
import Foundation

public enum BridgeSocketLocation {
    /// Stable per-user socket directory under ~/Library/Application Support.
    /// Unlike /tmp, this directory is not subject to periodic system cleanup.
    private static var stableDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("OpenIsland")
    }

    public static var defaultURL: URL {
        stableDirectoryURL.appendingPathComponent("bridge.sock")
    }

    /// Legacy path for backward compatibility with older hook binaries.
    public static var legacyURL: URL {
        URL(fileURLWithPath: "/tmp/open-island-\(getuid()).sock")
    }

    public static func currentURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["OPEN_ISLAND_SOCKET_PATH"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }

        if let legacyPath = environment["VIBE_ISLAND_SOCKET_PATH"], !legacyPath.isEmpty {
            return URL(fileURLWithPath: legacyPath)
        }

        return defaultURL
    }

    public static func uniqueTestURL() -> URL {
        URL(fileURLWithPath: "/tmp/open-island-test-\(UUID().uuidString).sock")
    }
}

public enum BridgeTransportError: Error, LocalizedError {
    case alreadyConnected
    case notConnected
    case malformedEnvelope
    case lineTooLong
    case responseTimedOut
    case listenerFailed(String)
    case socketPathTooLong
    case systemCallFailed(String, Int32)
    case writeWouldBlock

    public var errorDescription: String? {
        switch self {
        case .alreadyConnected:
            "The bridge client is already connected."
        case .notConnected:
            "The bridge client is not connected."
        case .malformedEnvelope:
            "The bridge transport received malformed data."
        case .lineTooLong:
            "The bridge transport received a line exceeding the maximum allowed size."
        case .responseTimedOut:
            "The local bridge timed out while waiting for a response."
        case let .listenerFailed(message):
            "The local bridge listener failed: \(message)"
        case .socketPathTooLong:
            "The Unix socket path is too long for `sockaddr_un`."
        case let .systemCallFailed(name, code):
            "\(name) failed with errno \(code)."
        case .writeWouldBlock:
            "The bridge transport could not flush a write within the allotted time (slow or stuck client)."
        }
    }
}

public struct BridgeHello: Equatable, Codable, Sendable {
    public var protocolVersion: Int
    public var serverLabel: String

    public init(protocolVersion: Int = 1, serverLabel: String = "local-bridge") {
        self.protocolVersion = protocolVersion
        self.serverLabel = serverLabel
    }
}

public enum BridgeClientRole: String, Codable, Sendable {
    case observer
}

public enum BridgeCommand: Equatable, Codable, Sendable {
    case registerClient(role: BridgeClientRole)
    case requestQuestion(sessionID: String, prompt: QuestionPrompt)
    case resolvePermission(sessionID: String, resolution: PermissionResolution)
    case answerQuestion(sessionID: String, response: QuestionPromptResponse)
    case processCodexHook(CodexHookPayload)
    case processClaudeHook(ClaudeHookPayload)
    case processOpenCodeHook(OpenCodeHookPayload)
    case processCursorHook(CursorHookPayload)
    case processGeminiHook(GeminiHookPayload)

    private enum CodingKeys: String, CodingKey {
        case type
        case role
        case sessionID
        case prompt
        case resolution
        case response
        case codexHook
        case claudeHook
        case openCodeHook
        case cursorHook
        case geminiHook
    }

    private enum CommandType: String, Codable {
        case registerClient
        case requestQuestion
        case resolvePermission
        case answerQuestion
        case processCodexHook
        case processClaudeHook
        case processOpenCodeHook
        case processCursorHook
        case processGeminiHook
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(CommandType.self, forKey: .type)

        switch type {
        case .registerClient:
            self = .registerClient(role: try container.decode(BridgeClientRole.self, forKey: .role))
        case .requestQuestion:
            self = .requestQuestion(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                prompt: try container.decode(QuestionPrompt.self, forKey: .prompt)
            )
        case .resolvePermission:
            self = .resolvePermission(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                resolution: try container.decode(PermissionResolution.self, forKey: .resolution)
            )
        case .answerQuestion:
            self = .answerQuestion(
                sessionID: try container.decode(String.self, forKey: .sessionID),
                response: try container.decode(QuestionPromptResponse.self, forKey: .response)
            )
        case .processCodexHook:
            self = .processCodexHook(try container.decode(CodexHookPayload.self, forKey: .codexHook))
        case .processClaudeHook:
            self = .processClaudeHook(try container.decode(ClaudeHookPayload.self, forKey: .claudeHook))
        case .processOpenCodeHook:
            self = .processOpenCodeHook(try container.decode(OpenCodeHookPayload.self, forKey: .openCodeHook))
        case .processCursorHook:
            self = .processCursorHook(try container.decode(CursorHookPayload.self, forKey: .cursorHook))
        case .processGeminiHook:
            self = .processGeminiHook(try container.decode(GeminiHookPayload.self, forKey: .geminiHook))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case let .registerClient(role):
            try container.encode(CommandType.registerClient, forKey: .type)
            try container.encode(role, forKey: .role)
        case let .requestQuestion(sessionID, prompt):
            try container.encode(CommandType.requestQuestion, forKey: .type)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(prompt, forKey: .prompt)
        case let .resolvePermission(sessionID, resolution):
            try container.encode(CommandType.resolvePermission, forKey: .type)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(resolution, forKey: .resolution)
        case let .answerQuestion(sessionID, response):
            try container.encode(CommandType.answerQuestion, forKey: .type)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(response, forKey: .response)
        case let .processCodexHook(payload):
            try container.encode(CommandType.processCodexHook, forKey: .type)
            try container.encode(payload, forKey: .codexHook)
        case let .processClaudeHook(payload):
            try container.encode(CommandType.processClaudeHook, forKey: .type)
            try container.encode(payload, forKey: .claudeHook)
        case let .processOpenCodeHook(payload):
            try container.encode(CommandType.processOpenCodeHook, forKey: .type)
            try container.encode(payload, forKey: .openCodeHook)
        case let .processCursorHook(payload):
            try container.encode(CommandType.processCursorHook, forKey: .type)
            try container.encode(payload, forKey: .cursorHook)
        case let .processGeminiHook(payload):
            try container.encode(CommandType.processGeminiHook, forKey: .type)
            try container.encode(payload, forKey: .geminiHook)
        }
    }
}

public enum BridgeResponse: Equatable, Codable, Sendable {
    case acknowledged
    case codexHookDirective(CodexHookDirective)
    case claudeHookDirective(ClaudeHookDirective)
    case openCodeHookDirective(OpenCodeHookDirective)
    case cursorHookDirective(CursorHookDirective)

    private enum CodingKeys: String, CodingKey {
        case type
        case directive
    }

    private enum ResponseType: String, Codable {
        case acknowledged
        case codexHookDirective
        case claudeHookDirective
        case openCodeHookDirective
        case cursorHookDirective
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(ResponseType.self, forKey: .type)

        switch type {
        case .acknowledged:
            self = .acknowledged
        case .codexHookDirective:
            self = .codexHookDirective(try container.decode(CodexHookDirective.self, forKey: .directive))
        case .claudeHookDirective:
            self = .claudeHookDirective(try container.decode(ClaudeHookDirective.self, forKey: .directive))
        case .openCodeHookDirective:
            self = .openCodeHookDirective(try container.decode(OpenCodeHookDirective.self, forKey: .directive))
        case .cursorHookDirective:
            self = .cursorHookDirective(try container.decode(CursorHookDirective.self, forKey: .directive))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case .acknowledged:
            try container.encode(ResponseType.acknowledged, forKey: .type)
        case let .codexHookDirective(directive):
            try container.encode(ResponseType.codexHookDirective, forKey: .type)
            try container.encode(directive, forKey: .directive)
        case let .claudeHookDirective(directive):
            try container.encode(ResponseType.claudeHookDirective, forKey: .type)
            try container.encode(directive, forKey: .directive)
        case let .openCodeHookDirective(directive):
            try container.encode(ResponseType.openCodeHookDirective, forKey: .type)
            try container.encode(directive, forKey: .directive)
        case let .cursorHookDirective(directive):
            try container.encode(ResponseType.cursorHookDirective, forKey: .type)
            try container.encode(directive, forKey: .directive)
        }
    }
}

public enum BridgeEnvelope: Equatable, Codable, Sendable {
    case hello(BridgeHello)
    case event(AgentEvent)
    case command(BridgeCommand)
    case response(BridgeResponse)

    private enum CodingKeys: String, CodingKey {
        case type
        case hello
        case event
        case command
        case response
    }

    private enum EnvelopeType: String, Codable {
        case hello
        case event
        case command
        case response
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(EnvelopeType.self, forKey: .type)

        switch type {
        case .hello:
            self = .hello(try container.decode(BridgeHello.self, forKey: .hello))
        case .event:
            self = .event(try container.decode(AgentEvent.self, forKey: .event))
        case .command:
            self = .command(try container.decode(BridgeCommand.self, forKey: .command))
        case .response:
            self = .response(try container.decode(BridgeResponse.self, forKey: .response))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case let .hello(payload):
            try container.encode(EnvelopeType.hello, forKey: .type)
            try container.encode(payload, forKey: .hello)
        case let .event(payload):
            try container.encode(EnvelopeType.event, forKey: .type)
            try container.encode(payload, forKey: .event)
        case let .command(payload):
            try container.encode(EnvelopeType.command, forKey: .type)
            try container.encode(payload, forKey: .command)
        case let .response(payload):
            try container.encode(EnvelopeType.response, forKey: .type)
            try container.encode(payload, forKey: .response)
        }
    }
}

public enum BridgeCodec {
    private static let newline = UInt8(ascii: "\n")

    public static func encodeLine(_ envelope: BridgeEnvelope) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970

        var data = try encoder.encode(envelope)
        data.append(newline)
        return data
    }

    /// Hard cap on a single un-terminated line (and thus the accumulated
    /// buffer). Any local process that can open the socket could otherwise
    /// stream bytes with no newline and grow app memory without bound — a
    /// trivial memory-exhaustion DoS. Bridge envelopes are tiny; 4 MB is
    /// orders of magnitude above any legitimate frame.
    public static let maxLineByteCount = 4 * 1024 * 1024

    public static func decodeLines(from buffer: inout Data) throws -> [BridgeEnvelope] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970

        var messages: [BridgeEnvelope] = []

        while let newlineIndex = buffer.firstIndex(of: newline) {
            let line = buffer.prefix(upTo: newlineIndex)
            buffer.removeSubrange(...newlineIndex)

            guard !line.isEmpty else {
                continue
            }

            do {
                let message = try decoder.decode(BridgeEnvelope.self, from: Data(line))
                messages.append(message)
            } catch {
                // Per-line error isolation: NDJSON is a stream of independent
                // frames, so one corrupt or unknown-schema line must not tear
                // down a long-lived connection (e.g. an observer event stream).
                // Skip the bad frame, keep the envelopes decoded so far, and
                // continue with the next line. A single diagnostic is logged to
                // stderr rather than throwing `.malformedEnvelope` — strictness-
                // sensitive callers (e.g. a single request/response client) can
                // observe an empty result instead. The `.lineTooLong` cap below
                // remains a throw: it is a DoS guard, not a recoverable parse
                // error.
                FileHandle.standardError.write(
                    Data("OpenIsland bridge: skipping malformed NDJSON line (\(line.count) bytes): \(error)\n".utf8)
                )
                continue
            }
        }

        // No newline yet but the buffer already exceeds the cap: the peer is
        // either malfunctioning or hostile. Surface as a transport error so
        // the caller drops the connection instead of buffering unboundedly.
        if buffer.count > maxLineByteCount {
            throw BridgeTransportError.lineTooLong
        }

        return messages
    }
}

func withUnixSocketAddress<T>(
    path: String,
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T
) throws -> T {
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)

    let pathBytes = Array(path.utf8)
    let maxPathLength = MemoryLayout.size(ofValue: address.sun_path)

    guard pathBytes.count < maxPathLength else {
        throw BridgeTransportError.socketPathTooLong
    }

    withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
        rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)

        for (index, byte) in pathBytes.enumerated() {
            rawBuffer[index] = byte
        }
    }

    let length = socklen_t(
        MemoryLayout.size(ofValue: address.sun_len) +
        MemoryLayout.size(ofValue: address.sun_family) +
        pathBytes.count + 1
    )

    return try withUnsafePointer(to: &address) { pointer in
        try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            try body(sockaddrPointer, length)
        }
    }
}

func makeSocketNonBlocking(_ fileDescriptor: Int32) throws {
    let currentFlags = fcntl(fileDescriptor, F_GETFL)
    guard currentFlags != -1 else {
        throw BridgeTransportError.systemCallFailed("fcntl(F_GETFL)", errno)
    }

    guard fcntl(fileDescriptor, F_SETFL, currentFlags | O_NONBLOCK) != -1 else {
        throw BridgeTransportError.systemCallFailed("fcntl(F_SETFL)", errno)
    }
}

func disableSocketSigPipe(_ fileDescriptor: Int32) throws {
    var enabled: Int32 = 1
    guard setsockopt(
        fileDescriptor,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &enabled,
        socklen_t(MemoryLayout<Int32>.size)
    ) != -1 else {
        throw BridgeTransportError.systemCallFailed("setsockopt(SO_NOSIGPIPE)", errno)
    }
}

func writeAll(_ data: Data, to fileDescriptor: Int32) throws {
    var remaining = data[...]

    // The socket is non-blocking, so a full send buffer surfaces as
    // EAGAIN/EWOULDBLOCK.  writeAll runs synchronously on the bridge's single
    // serial queue (see BridgeServer.send/broadcast), so an unbounded retry
    // loop on a slow/stuck client would head-of-line stall accept + every
    // other client's reads and writes.  Bound the accumulated backoff to a
    // hard ceiling; once exceeded we throw writeWouldBlock and the caller
    // drops the offending client via its removeClient-on-throw path instead of
    // spinning the shared queue forever.
    //
    // Ceiling: ~250 ms total. We back off 1 ms per stall (matching the prior
    // cadence) and abort once cumulative sleep time crosses the deadline.
    let maxBackoffMicroseconds: UInt64 = 250_000
    let stepMicroseconds: useconds_t = 1_000
    var accumulatedBackoffMicroseconds: UInt64 = 0

    while !remaining.isEmpty {
        let bytesWritten = remaining.withUnsafeBytes { rawBuffer -> Int in
            let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return write(fileDescriptor, baseAddress, rawBuffer.count)
        }

        if bytesWritten > 0 {
            remaining.removeFirst(bytesWritten)
            // Forward progress resets the backoff budget: a client draining
            // slowly but steadily should not be dropped mid-message.
            accumulatedBackoffMicroseconds = 0
            continue
        }

        if bytesWritten == -1 && (errno == EAGAIN || errno == EWOULDBLOCK) {
            if accumulatedBackoffMicroseconds >= maxBackoffMicroseconds {
                throw BridgeTransportError.writeWouldBlock
            }
            usleep(stepMicroseconds)
            accumulatedBackoffMicroseconds += UInt64(stepMicroseconds)
            continue
        }

        throw BridgeTransportError.systemCallFailed("write", errno)
    }
}
