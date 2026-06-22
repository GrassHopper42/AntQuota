import AntQuotaCore
import Darwin
import Foundation

final class LocalOTLPReceiver: @unchecked Sendable {
    private let store: ClaudeTelemetryStore
    private let ingestor = ClaudeOTLPMetricIngestor()
    private let queue = DispatchQueue(label: "antquota.local-otlp-receiver")
    private let port: UInt16
    private let onMetricsAccepted: @Sendable (Int) -> Void
    private var serverSocket: Int32 = -1

    init(
        store: ClaudeTelemetryStore,
        port: UInt16 = 4318,
        onMetricsAccepted: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        self.store = store
        self.port = port
        self.onMetricsAccepted = onMetricsAccepted
    }

    func start() {
        guard serverSocket == -1 else {
            return
        }

        let socketDescriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketDescriptor >= 0 else {
            print("AntQuota OTLP receiver could not create socket: \(Self.errnoDescription())")
            return
        }

        var reuse: Int32 = 1
        Darwin.setsockopt(
            socketDescriptor,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuse,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.bind(socketDescriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            print("AntQuota OTLP receiver unavailable on 127.0.0.1:\(port): \(Self.errnoDescription())")
            Darwin.close(socketDescriptor)
            return
        }

        guard Darwin.listen(socketDescriptor, SOMAXCONN) == 0 else {
            print("AntQuota OTLP receiver could not listen on 127.0.0.1:\(port): \(Self.errnoDescription())")
            Darwin.close(socketDescriptor)
            return
        }

        serverSocket = socketDescriptor
        queue.async { [weak self] in
            self?.acceptLoop(socketDescriptor)
        }
    }

    func stop() {
        let socketDescriptor = serverSocket
        serverSocket = -1
        guard socketDescriptor >= 0 else {
            return
        }
        Darwin.shutdown(socketDescriptor, SHUT_RDWR)
        Darwin.close(socketDescriptor)
    }

    deinit {
        stop()
    }

    private func acceptLoop(_ socketDescriptor: Int32) {
        while serverSocket == socketDescriptor {
            let clientSocket = Darwin.accept(socketDescriptor, nil, nil)
            if clientSocket < 0 {
                if errno == EINTR {
                    continue
                }
                if serverSocket == socketDescriptor {
                    print("AntQuota OTLP accept failed: \(Self.errnoDescription())")
                }
                break
            }

            Task.detached(priority: .utility) { [weak self] in
                await self?.handle(clientSocket)
            }
        }
    }

    private func handle(_ clientSocket: Int32) async {
        defer {
            Darwin.close(clientSocket)
        }

        var noSigPipe: Int32 = 1
        Darwin.setsockopt(
            clientSocket,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        let httpResponse: HTTPResponse
        switch Self.readRequest(from: clientSocket) {
        case .success(let request):
            httpResponse = await response(for: request)
        case .failure(let failureResponse):
            httpResponse = failureResponse
        }

        Self.send(httpResponse, to: clientSocket)
    }

    private func response(for request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.pathWithoutQuery) {
        case ("POST", "/v1/metrics"):
            do {
                let count = try await ingestor.ingestMetricsJSON(request.body, into: store)
                if count > 0 {
                    onMetricsAccepted(count)
                }
                return .json(status: 200, reason: "OK", body: #"{"accepted":\#(count)}"#)
            } catch {
                return .badRequest("Invalid OTLP metrics JSON")
            }
        case ("POST", "/v1/logs"):
            return .json(status: 200, reason: "OK", body: #"{"accepted":true}"#)
        default:
            return .notFound()
        }
    }

    private static func readRequest(from clientSocket: Int32) -> Result<HTTPRequest, HTTPResponse> {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)

        while data.count <= HTTPRequest.maxBytes {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.recv(clientSocket, rawBuffer.baseAddress, rawBuffer.count, 0)
            }

            if bytesRead > 0 {
                buffer.withUnsafeBytes { rawBuffer in
                    if let baseAddress = rawBuffer.baseAddress {
                        data.append(baseAddress.assumingMemoryBound(to: UInt8.self), count: bytesRead)
                    }
                }

                switch parseRequest(from: data) {
                case .success(.some(let request)):
                    return .success(request)
                case .success(nil):
                    continue
                case .failure(let response):
                    return .failure(response)
                }
            }

            if bytesRead == 0 {
                return .failure(.badRequest("Incomplete HTTP request"))
            }

            if errno == EINTR {
                continue
            }

            return .failure(.badRequest("HTTP read failed"))
        }

        return .failure(.payloadTooLarge())
    }

    private static func parseRequest(from data: Data) -> Result<HTTPRequest?, HTTPResponse> {
        guard data.count <= HTTPRequest.maxBytes else {
            return .failure(.payloadTooLarge())
        }

        guard let headerBoundary = data.headerBoundary else {
            return .success(nil)
        }

        let headerData = data[..<headerBoundary.range.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .failure(.badRequest("Invalid HTTP headers"))
        }

        let normalizedHeader = headerText.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalizedHeader.split(separator: "\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else {
            return .failure(.badRequest("Missing HTTP request line"))
        }
        lines.removeFirst()

        let requestParts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else {
            return .failure(.badRequest("Invalid HTTP request line"))
        }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                continue
            }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[name] = value
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        guard contentLength <= HTTPRequest.maxBodyBytes else {
            return .failure(.payloadTooLarge())
        }

        let bodyStart = headerBoundary.range.upperBound
        let totalLength = bodyStart + contentLength
        guard data.count >= totalLength else {
            return .success(nil)
        }

        let body = data[bodyStart..<totalLength]
        return .success(HTTPRequest(
            method: String(requestParts[0]),
            path: String(requestParts[1]),
            headers: headers,
            body: Data(body)
        ))
    }

    private static func send(_ response: HTTPResponse, to clientSocket: Int32) {
        let payload = response.payload
        payload.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }

            var totalSent = 0
            while totalSent < payload.count {
                let sent = Darwin.send(
                    clientSocket,
                    baseAddress.advanced(by: totalSent),
                    payload.count - totalSent,
                    0
                )

                if sent > 0 {
                    totalSent += sent
                } else if sent < 0, errno == EINTR {
                    continue
                } else {
                    return
                }
            }
        }
    }

    private static func errnoDescription() -> String {
        String(cString: strerror(errno))
    }
}

private struct HTTPRequest: Sendable {
    static let maxBodyBytes = 2 * 1024 * 1024
    static let maxBytes = maxBodyBytes + 16 * 1024

    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    var pathWithoutQuery: String {
        path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
    }
}

private struct HTTPResponse: Error, Sendable {
    let status: Int
    let reason: String
    let contentType: String
    let body: Data

    var payload: Data {
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    private var header: String {
        "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    }

    static func json(status: Int, reason: String, body: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            reason: reason,
            contentType: "application/json",
            body: Data(body.utf8)
        )
    }

    static func badRequest(_ message: String) -> HTTPResponse {
        json(status: 400, reason: "Bad Request", body: #"{"error":"\#(message)"}"#)
    }

    static func notFound() -> HTTPResponse {
        json(status: 404, reason: "Not Found", body: #"{"error":"not found"}"#)
    }

    static func payloadTooLarge() -> HTTPResponse {
        json(status: 413, reason: "Payload Too Large", body: #"{"error":"payload too large"}"#)
    }
}

private struct HeaderBoundary {
    let range: Range<Data.Index>
}

private extension Data {
    var headerBoundary: HeaderBoundary? {
        if let range = range(of: Data([13, 10, 13, 10])) {
            return HeaderBoundary(range: range)
        }
        if let range = range(of: Data([10, 10])) {
            return HeaderBoundary(range: range)
        }
        return nil
    }
}
