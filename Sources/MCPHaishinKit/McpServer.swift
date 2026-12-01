import Foundation
import Network
import MCP

/// An authenticated, opt-in IPv4-loopback MCP server. The application owns its lifetime.
/// No camera, microphone, permissions, or credentials are logged or started automatically.
public actor McpServer {
    /// Validated listener and credential settings. Keep the token outside URLs and public logs.
    public struct Configuration: Sendable {
        /// TCP port, in 1...65535. Each running instance needs a distinct port.
        public let port: UInt16
        /// Instance credential; share only with approved clients.
        public let bearerToken: String
        /// Creates settings. A missing token generates two random UUIDs.
        /// - Throws: An invalid-argument error for port zero or a non URL-safe 32...256-byte token.
        public init(port: UInt16 = 8080, bearerToken: String = UUID().uuidString + UUID().uuidString) throws {
            guard port != 0, (32...256).contains(bearerToken.utf8.count),
                  bearerToken.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95,126].contains($0) }) else {
                throw MCPError.invalidParams("Invalid port or token")
            }
            self.port = port; self.bearerToken = bearerToken
        }
    }
    /// Application-owned tool implementation, executed asynchronously. Validate arguments in the handler.
    public typealias Handler = @Sendable ([String: Value]) async throws -> CallTool.Result
    /// Listener settings; credentials are never included in the endpoint URL.
    public let configuration: Configuration
    /// Loopback URL for approved MCP clients.
    public nonisolated let endpoint: URL
    private var tools: [String: (Tool, Handler)] = [:]
    private var listener: NWListener?
    private var startup: Task<Void, any Error>?
    private var generation = UUID()
    private var termination: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var stoppingID: UUID?
    private var connections: [UUID: NWConnection] = [:]
    private let queue = DispatchQueue(label: "com.haishinkit.mcp.http")

    /// Creates a stopped server. Register tools before calling `start()`.
    public init(configuration: Configuration) {
        self.configuration = configuration
        endpoint = URL(string: "http://127.0.0.1:\(configuration.port)/mcp")!
    }
    /// Registers an application-approved tool while stopped; duplicate names are rejected.
    /// - Parameters:
    ///   - tool: Official MCP tool schema and description.
    ///   - handler: Asynchronous implementation; captures must respect their controller's isolation.
    /// - Throws: Invalid-argument error for duplicate names or registration while listening.
    public func addTool(_ tool: Tool, handler: @escaping Handler) throws {
        guard listener == nil, tools[tool.name] == nil else { throw MCPError.invalidParams("Tool registration is closed or duplicated") }
        tools[tool.name] = (tool, handler)
    }
    /// Opens only 127.0.0.1. Repeated calls while running are harmless.
    /// - Throws: Network listener errors. Call `stop()` when the owning application closes.
    public func start() async throws {
        if let stopping {
            let operation = stoppingID
            await stopping.value
            if stoppingID == operation { self.stopping = nil; stoppingID = nil }
        }
        if let startup {
            let operation = generation
            try await startup.value
            guard generation == operation else { throw CancellationError() }
            return
        }
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: configuration.port)!)
        let newListener = try NWListener(using: parameters)
        let operation = UUID(); generation = operation; listener = newListener
        newListener.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection, generation: operation) } }
        let queue = self.queue
        let ended = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        termination = Task { for await _ in ended.stream { return } }
        let pending = Task {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let gate = StartupGate(continuation)
                newListener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: gate.finish(nil)
                    case .failed(let error): gate.finish(error); ended.continuation.yield(()); ended.continuation.finish()
                    case .cancelled: gate.finish(CancellationError()); ended.continuation.yield(()); ended.continuation.finish()
                    default: break
                    }
                }
                newListener.start(queue: queue)
            }
        }
        startup = pending
        do {
            try await pending.value
            guard generation == operation else { throw CancellationError() }
            startup = nil
        } catch {
            newListener.cancel()
            if generation == operation { listener = nil; startup = nil }
            throw error
        }
    }
    /// Cancels pending startup, the listener and all owned connections. Tools remain registered for restart.
    public func stop() async {
        if let stopping { await stopping.value; return }
        let listener = self.listener, startup = self.startup, termination = self.termination
        generation = UUID(); self.listener = nil; self.startup = nil; self.termination = nil
        let operation = UUID(); stoppingID = operation
        let pending = Task {
            listener?.cancel(); startup?.cancel()
            await termination?.value
        }
        stopping = pending
        connections.values.forEach { $0.cancel() }; connections.removeAll()
        await pending.value
        if stoppingID == operation { stopping = nil; stoppingID = nil }
    }
    private func accept(_ connection: NWConnection, generation: UUID) {
        guard self.generation == generation, listener != nil, connections.count < 16 else { connection.cancel(); return }
        let id = UUID(); connections[id] = connection
        connection.start(queue: queue)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            await self?.close(id)
        }
        read(connection, id: id, data: Data())
    }
    private func close(_ id: UUID) { connections.removeValue(forKey: id)?.cancel() }
    private func read(_ connection: NWConnection, id: UUID, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, done, error in
            var next = data; if let chunk { next.append(chunk) }
            let collected = next
            Task { await self?.consume(connection, id: id, data: collected, ended: done || error != nil) }
        }
    }
    private func consume(_ connection: NWConnection, id: UUID, data: Data, ended: Bool) async {
        guard connections[id] != nil else { return }
        do {
            guard let request = try HTTPParser.parse(data) else {
                if ended { close(id) } else { read(connection, id: id, data: data) }; return
            }
            let response = await handle(request)
            let body = response.bodyData ?? Data()
            var headers = response.headers
            headers["Content-Length"] = String(body.count); headers["Connection"] = "close"
            var bytes = Data("HTTP/1.1 \(response.statusCode) Response\r\n".utf8)
            for (key,value) in headers { bytes.append(Data("\(key): \(value)\r\n".utf8)) }
            bytes.append(Data("\r\n".utf8)); bytes.append(body)
            connection.send(content: bytes, completion: .contentProcessed { [weak self] _ in Task { await self?.close(id) } })
        } catch { close(id) }
    }
    // A fresh official server/transport per stateless request prevents request-ID collisions across clients.
    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.header("Origin") == nil,
              request.header("Host") == "127.0.0.1:\(configuration.port)" || request.header("Host") == "localhost:\(configuration.port)" else {
            return .error(statusCode: 403, .invalidRequest("Forbidden host or origin"))
        }
        guard request.header("Authorization") == "Bearer \(configuration.bearerToken)" else {
            return .error(statusCode: 401, .invalidRequest("Authorization required"))
        }
        guard request.path == "/mcp" else { return .error(statusCode: 404, .invalidRequest("Unknown path")) }
        let server = Server(name: "MCPHaishinKit", version: "0.1.0", capabilities: .init(tools: .init()))
        let registered = tools
        await server.withMethodHandler(ListTools.self) { _ in .init(tools: registered.values.map(\.0).sorted { $0.name < $1.name }) }
        await server.withMethodHandler(CallTool.self) { params in
            guard let entry = registered[params.name] else { throw MCPError.methodNotFound("Unknown tool") }
            do { return try await entry.1(params.arguments ?? [:]) }
            catch { return .init(content: [.text("Tool operation failed")], isError: true) }
        }
        let transport = StatelessHTTPServerTransport()
        do {
            try await server.start(transport: transport)
            let response = await transport.handleRequest(request)
            await server.stop()
            return response
        } catch { return .error(statusCode: 500, .internalError("MCP transport failed")) }
    }
}

private final class StartupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    init(_ continuation: CheckedContinuation<Void, any Error>) { self.continuation = continuation }
    func finish(_ error: (any Error)?) {
        lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
        if let error { pending?.resume(throwing: error) } else { pending?.resume() }
    }
}

enum HTTPParser {
    static func parse(_ data: Data) throws -> HTTPRequest? {
        guard data.count <= 1_064_960 else { throw MCPError.invalidRequest("Request too large") }
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            guard data.count <= 16384 else { throw MCPError.invalidRequest("Headers too large") }; return nil
        }
        guard split.lowerBound <= 16384, let text = String(data: data[..<split.lowerBound], encoding: .utf8) else { throw MCPError.invalidRequest("Headers invalid") }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" else { throw MCPError.invalidRequest("Request invalid") }
        var headers: [String:String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw MCPError.invalidRequest("Header invalid") }
            let name = String(line[..<colon]).lowercased()
            guard headers[name] == nil else { throw MCPError.invalidRequest("Duplicate header") }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil, let length = Int(headers["content-length"] ?? "0"), (0...1_048_576).contains(length) else { throw MCPError.invalidRequest("Body framing invalid") }
        guard data.count >= split.upperBound + length else { return nil }
        return HTTPRequest(method: String(first[0]), headers: headers, body: Data(data[split.upperBound..<(split.upperBound+length)]), path: String(first[1]))
    }
}

extension McpServer {
    /// Registers the built-in connectivity and approved frame tools before start.
    /// - Parameter capture: Output explicitly attached by the host app. Detach and clear it when access ends.
    /// - Throws: Duplicate tool names or registration after listener startup.
    public func addCaptureTools(_ capture: FrameCapture) throws {
        try addTool(Tool(name: "hello_swift", description: "Check the Swift MCP connection", inputSchema: .object(["type": .string("object")]))) { _ in
            .init(content: [.text("Hello from HaishinKit on Swift!")])
        }
        try addTool(Tool(name: "capture_frame", description: "Capture the approved composition or playback frame", inputSchema: .object([
            "type": .string("object"), "properties": .object([
                "maxWidth": .object(["type": .string("integer"), "minimum": .int(32), "maximum": .int(1920)]),
                "quality": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(100)])
            ]), "additionalProperties": .bool(false)
        ]))) { arguments in
            guard Set(arguments.keys).isSubset(of: ["maxWidth", "quality"]),
                  arguments["maxWidth"] == nil || arguments["maxWidth"]?.intValue != nil,
                  arguments["quality"] == nil || arguments["quality"]?.intValue != nil else {
                throw MCPError.invalidParams("Capture arguments must be known integer fields")
            }
            return try await Task.detached {
                try capture.capture(maxWidth: arguments["maxWidth"]?.intValue ?? 1280, quality: arguments["quality"]?.intValue ?? 85)
            }.value
        }
    }
}
