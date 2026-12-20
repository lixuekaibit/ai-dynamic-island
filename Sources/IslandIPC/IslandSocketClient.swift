import Darwin
import Foundation
import IslandCore

public struct IslandSocketClient: Sendable {
    public let socketPath: String

    public init(socketPath: String = IslandPaths.defaultSocketPath) {
        self.socketPath = socketPath
    }

    public func sendOneWay(_ payload: IPCPayload, connectTimeout: TimeInterval = 1.0) throws {
        let envelope = IPCEnvelope(payload: payload)
        guard let data = try? IPCJSONCodec.encodeLine(envelope) else {
            throw IslandSocketError.invalidPayload
        }
        let fd = try UnixSocketIO.connect(path: socketPath, timeout: connectTimeout)
        defer { Darwin.close(fd) }
        try UnixSocketIO.writeAll(fd: fd, data: data, timeout: max(connectTimeout, 1.0))
    }

    public func sendAndAwaitResponse(
        _ payload: IPCPayload,
        connectTimeout: TimeInterval = 1.0,
        responseTimeout: TimeInterval = 120.0
    ) throws -> IPCEnvelope {
        guard responseTimeout > 0 else {
            throw IslandSocketError.timedOut
        }
        let envelope = IPCEnvelope(payload: payload)
        guard let data = try? IPCJSONCodec.encodeLine(envelope) else {
            throw IslandSocketError.invalidPayload
        }

        let effectiveConnectTimeout = min(connectTimeout, responseTimeout)
        let deadline = UnixSocketIO.deadlineNanos(after: responseTimeout)
        let fd = try UnixSocketIO.connect(path: socketPath, timeout: effectiveConnectTimeout)
        defer { Darwin.close(fd) }

        let writeRemaining = TimeInterval(UnixSocketIO.remainingMilliseconds(until: deadline)) / 1000.0
        guard writeRemaining > 0 else {
            throw IslandSocketError.timedOut
        }
        try UnixSocketIO.writeAll(fd: fd, data: data, timeout: writeRemaining)

        let readRemaining = TimeInterval(UnixSocketIO.remainingMilliseconds(until: deadline)) / 1000.0
        guard readRemaining > 0 else {
            throw IslandSocketError.timedOut
        }
        var buffer = Data()
        guard let line = try UnixSocketIO.readLine(fd: fd, buffer: &buffer, timeout: readRemaining),
              !line.isEmpty else {
            throw IslandSocketError.unexpectedResponse
        }

        guard let response = try? IPCJSONCodec.decodeLine(line) else {
            throw IslandSocketError.invalidPayload
        }
        return response
    }

    public func ping(timeout: TimeInterval = 1.0) throws -> String {
        let response = try sendAndAwaitResponse(
            .ping,
            connectTimeout: timeout,
            responseTimeout: timeout
        )
        guard case .pong(let serverVersion) = response.payload else {
            throw IslandSocketError.unexpectedResponse
        }
        return serverVersion
    }

    public func requestApproval(
        _ request: ApprovalRequest,
        timeout: TimeInterval? = nil
    ) throws -> ApprovalResponse {
        let effectiveTimeout = timeout ?? TimeInterval(max(1, request.timeoutSeconds))
        let response = try sendAndAwaitResponse(
            .approvalRequest(request),
            connectTimeout: min(1.0, effectiveTimeout),
            responseTimeout: effectiveTimeout
        )
        guard case .approvalResponse(let approvalResponse) = response.payload,
              approvalResponse.requestID == request.id else {
            throw IslandSocketError.unexpectedResponse
        }
        return approvalResponse
    }
}
