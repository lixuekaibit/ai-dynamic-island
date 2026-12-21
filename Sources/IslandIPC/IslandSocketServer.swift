import Darwin
import Foundation
import IslandCore

public final class IslandSocketServer: @unchecked Sendable {
    public struct Handlers: Sendable {
        public var onAgentUpsert: (@Sendable (AgentInstance) async -> Void)?
        public var onAgentRemove: (@Sendable (String) async -> Void)?
        public var onApprovalRequest: (@Sendable (ApprovalRequest) async -> ApprovalResponse?)?
        public var onApprovalDisconnected: (@Sendable ([String]) async -> Void)?
        public var onExtensionNotice: (@Sendable (ExtensionNotice) async -> Void)?
        public var onToolActivity: (@Sendable (ToolActivityEvent) async -> Void)?
        public var onSessionRuntimeInfo: (@Sendable (AgentSessionRuntimeInfo) async -> Void)?
        public var onClientActivity: (@Sendable (Bool) async -> Void)?

        public init(
            onAgentUpsert: (@Sendable (AgentInstance) async -> Void)? = nil,
            onAgentRemove: (@Sendable (String) async -> Void)? = nil,
            onApprovalRequest: (@Sendable (ApprovalRequest) async -> ApprovalResponse?)? = nil,
            onApprovalDisconnected: (@Sendable ([String]) async -> Void)? = nil,
            onExtensionNotice: (@Sendable (ExtensionNotice) async -> Void)? = nil,
            onToolActivity: (@Sendable (ToolActivityEvent) async -> Void)? = nil,
            onSessionRuntimeInfo: (@Sendable (AgentSessionRuntimeInfo) async -> Void)? = nil,
            onClientActivity: (@Sendable (Bool) async -> Void)? = nil
        ) {
            self.onAgentUpsert = onAgentUpsert
            self.onAgentRemove = onAgentRemove
            self.onApprovalRequest = onApprovalRequest
            self.onApprovalDisconnected = onApprovalDisconnected
            self.onExtensionNotice = onExtensionNotice
            self.onToolActivity = onToolActivity
            self.onSessionRuntimeInfo = onSessionRuntimeInfo
            self.onClientActivity = onClientActivity
        }
    }

    private final class ClientConnection: @unchecked Sendable {
        let id = UUID()
        private let stateLock = NSLock()
        private let writeLock = NSLock()
        private var rawFD: Int32
        private var isCancelled = false
        private var retainCount = 0

        init(fd: Int32) {
            self.rawFD = fd
        }

        var isOpen: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return !isCancelled && rawFD >= 0
        }

        func acquireFD() -> Int32? {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard !isCancelled, rawFD >= 0 else { return nil }
            retainCount += 1
            return rawFD
        }

        func releaseFD() {
            var fdToClose: Int32 = -1
            stateLock.lock()
            retainCount -= 1
            if retainCount == 0, isCancelled, rawFD >= 0 {
                fdToClose = rawFD
                rawFD = -1
            }
            stateLock.unlock()
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }

        func writeLine(_ data: Data, timeout: TimeInterval = 5.0) -> Bool {
            writeLock.lock()
            defer { writeLock.unlock() }
            guard let fd = acquireFD() else { return false }
            defer { releaseFD() }
            do {
                try UnixSocketIO.writeAll(fd: fd, data: data, timeout: timeout)
                return true
            } catch {
                return false
            }
        }

        func cancel() {
            var fdToClose: Int32 = -1
            stateLock.lock()
            if isCancelled {
                stateLock.unlock()
                return
            }
            isCancelled = true
            if rawFD >= 0 {
                _ = Darwin.shutdown(rawFD, SHUT_RDWR)
                if retainCount == 0 {
                    fdToClose = rawFD
                    rawFD = -1
                }
            }
            stateLock.unlock()
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }
    }

    public let socketPath: String

    private let stateLock = NSLock()
    private let handlers: Handlers
    private let acceptQueue = DispatchQueue(
        label: "com.aidi.socket-server.accept",
        qos: .userInitiated
    )
    private let clientQueue = DispatchQueue(
        label: "com.aidi.socket-server.clients",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private var isRunning = false
    private var acceptSource: DispatchSourceRead?
    private var activeConnections: [UUID: ClientConnection] = [:]
    private var pendingApprovals: [String: ClientConnection] = [:]
    private var connectionPendingIDs: [UUID: Set<String>] = [:]
    private var activeActivityCount = 0

    public init(
        socketPath: String = IslandPaths.defaultSocketPath,
        handlers: Handlers = Handlers()
    ) {
        self.socketPath = socketPath
        self.handlers = handlers
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        var address = try UnixSocketIO.makeSockAddr(path: socketPath)

        let parentURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentURL.path) {
            try FileManager.default.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        if Darwin.unlink(socketPath) != 0 {
            let err = errno
            if err != ENOENT {
                throw IslandSocketError.connectionFailed(err)
            }
        }

        let listenFD = try UnixSocketIO.createStreamSocket()
        UnixSocketIO.setNonBlocking(fd: listenFD)

        let bindResult: Int32 = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                Darwin.bind(listenFD, sockAddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bindResult != 0 {
            let err = errno
            Darwin.close(listenFD)
            throw IslandSocketError.connectionFailed(err)
        }

        if Darwin.chmod(socketPath, 0o600) != 0 {
            let err = errno
            Darwin.close(listenFD)
            _ = Darwin.unlink(socketPath)
            throw IslandSocketError.connectionFailed(err)
        }

        if Darwin.listen(listenFD, 64) != 0 {
            let err = errno
            Darwin.close(listenFD)
            _ = Darwin.unlink(socketPath)
            throw IslandSocketError.connectionFailed(err)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingClients(listenFD: listenFD)
        }
        source.setCancelHandler {
            Darwin.close(listenFD)
        }

        var shouldCancelImmediately = false
        stateLock.lock()
        if isRunning {
            shouldCancelImmediately = true
        } else {
            isRunning = true
            acceptSource = source
        }
        stateLock.unlock()

        if shouldCancelImmediately {
            source.cancel()
            return
        }

        source.resume()
    }

    public func stop() {
        let sourceToCancel: DispatchSourceRead?
        let connectionsToCancel: [ClientConnection]
        let shouldUnlink: Bool

        stateLock.lock()
        shouldUnlink = isRunning
        isRunning = false
        sourceToCancel = acceptSource
        acceptSource = nil
        connectionsToCancel = Array(activeConnections.values)
        activeConnections.removeAll()
        pendingApprovals.removeAll()
        connectionPendingIDs.removeAll()
        stateLock.unlock()

        sourceToCancel?.cancel()
        for connection in connectionsToCancel {
            connection.cancel()
        }
        if shouldUnlink {
            _ = Darwin.unlink(socketPath)
        }
    }

    public func sendApprovalResponse(_ response: ApprovalResponse) async -> Bool {
        let connection = removePendingApproval(requestID: response.requestID)
        guard let connection else {
            return false
        }
        let envelope = IPCEnvelope(payload: .approvalResponse(response))
        guard let data = try? IPCJSONCodec.encodeLine(envelope) else {
            return false
        }
        return connection.writeLine(data)
    }

    private func acceptPendingClients(listenFD: Int32) {
        while true {
            var clientAddress = sockaddr_un()
            var addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                    Darwin.accept(listenFD, sockAddrPtr, &addressLength)
                }
            }

            if clientFD < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                return
            }

            UnixSocketIO.disableSigPipe(fd: clientFD)
            UnixSocketIO.setNonBlocking(fd: clientFD)

            let connection = ClientConnection(fd: clientFD)
            var accepted = false
            stateLock.lock()
            if isRunning {
                activeConnections[connection.id] = connection
                accepted = true
            }
            stateLock.unlock()

            guard accepted else {
                connection.cancel()
                continue
            }

            startClientSession(connection)
        }
    }

    private func startClientSession(_ connection: ClientConnection) {
        let (stream, continuation) = AsyncStream<IPCEnvelope>.makeStream()

        Task { [weak self] in
            guard let self else { return }
            let becameActive = self.incrementActivityCount()
            if becameActive {
                await self.handlers.onClientActivity?(true)
            }

            for await envelope in stream {
                await self.handleEnvelope(envelope, on: connection)
            }

            let becameIdle = self.decrementActivityCount()
            if becameIdle {
                await self.handlers.onClientActivity?(false)
            }
        }

        clientQueue.async { [weak self] in
            guard let self else {
                continuation.finish()
                connection.cancel()
                return
            }
            self.readLoop(connection: connection, continuation: continuation)
        }
    }

    private func readLoop(
        connection: ClientConnection,
        continuation: AsyncStream<IPCEnvelope>.Continuation
    ) {
        defer {
            continuation.finish()
            unregisterConnection(connection)
            connection.cancel()
        }

        var buffer = Data()
        while connection.isOpen {
            guard let fd = connection.acquireFD() else {
                return
            }

            let lineResult: Result<Data?, Error>
            do {
                let line = try UnixSocketIO.readLine(fd: fd, buffer: &buffer, timeout: 0.25)
                lineResult = .success(line)
            } catch {
                lineResult = .failure(error)
            }
            connection.releaseFD()

            switch lineResult {
            case .success(let maybeLine):
                guard let line = maybeLine else {
                    return
                }
                if line.isEmpty {
                    continue
                }
                guard let envelope = try? IPCJSONCodec.decodeLine(line) else {
                    continue
                }
                continuation.yield(envelope)

            case .failure(let error):
                if case IslandSocketError.timedOut = error {
                    continue
                }
                return
            }
        }
    }

    private func handleEnvelope(_ envelope: IPCEnvelope, on connection: ClientConnection) async {
        switch envelope.payload {
        case .ping:
            let pong = IPCEnvelope(payload: .pong(serverVersion: IslandCoreModule.version))
            if let data = try? IPCJSONCodec.encodeLine(pong) {
                _ = connection.writeLine(data)
            }

        case .pong, .approvalResponse:
            break

        case .agentUpsert(let agent):
            await handlers.onAgentUpsert?(agent)

        case .agentRemove(let agentID):
            await handlers.onAgentRemove?(agentID)

        case .extensionNotice(let notice):
            await handlers.onExtensionNotice?(notice)

        case .toolActivity(let event):
            await handlers.onToolActivity?(event)

        case .sessionRuntimeInfo(let info):
            await handlers.onSessionRuntimeInfo?(info)

        case .approvalRequest(let request):
            guard let handler = handlers.onApprovalRequest else {
                return
            }
            let registered = registerPendingApproval(requestID: request.id, connection: connection)
            guard registered else {
                return
            }
            if let immediate = await handler(request) {
                let removed = removePendingApprovalIfMatches(
                    requestID: request.id,
                    connectionID: connection.id
                )
                guard removed else { return }
                let responseEnvelope = IPCEnvelope(payload: .approvalResponse(immediate))
                if let data = try? IPCJSONCodec.encodeLine(responseEnvelope) {
                    _ = connection.writeLine(data)
                }
            }
        }
    }

    private func registerPendingApproval(requestID: String, connection: ClientConnection) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isRunning, connection.isOpen else {
            return false
        }
        pendingApprovals[requestID] = connection
        connectionPendingIDs[connection.id, default: []].insert(requestID)
        return true
    }

    private func removePendingApproval(requestID: String) -> ClientConnection? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let connection = pendingApprovals.removeValue(forKey: requestID) else {
            return nil
        }
        connectionPendingIDs[connection.id]?.remove(requestID)
        if connectionPendingIDs[connection.id]?.isEmpty == true {
            connectionPendingIDs.removeValue(forKey: connection.id)
        }
        return connection
    }

    private func removePendingApprovalIfMatches(requestID: String, connectionID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let existing = pendingApprovals[requestID], existing.id == connectionID else {
            return false
        }
        pendingApprovals.removeValue(forKey: requestID)
        connectionPendingIDs[connectionID]?.remove(requestID)
        if connectionPendingIDs[connectionID]?.isEmpty == true {
            connectionPendingIDs.removeValue(forKey: connectionID)
        }
        return true
    }

    private func unregisterConnection(_ connection: ClientConnection) {
        var orphanedIDs: [String] = []
        stateLock.lock()
        activeConnections.removeValue(forKey: connection.id)
        if let pendingIDs = connectionPendingIDs.removeValue(forKey: connection.id) {
            for requestID in pendingIDs {
                if pendingApprovals[requestID]?.id == connection.id {
                    pendingApprovals.removeValue(forKey: requestID)
                    orphanedIDs.append(requestID)
                }
            }
        }
        stateLock.unlock()

        if !orphanedIDs.isEmpty, let onApprovalDisconnected = handlers.onApprovalDisconnected {
            let sortedIDs = orphanedIDs.sorted()
            Task {
                await onApprovalDisconnected(sortedIDs)
            }
        }
    }

    private func incrementActivityCount() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        let wasIdle = (activeActivityCount == 0)
        activeActivityCount += 1
        return wasIdle
    }

    private func decrementActivityCount() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if activeActivityCount > 0 {
            activeActivityCount -= 1
        }
        return activeActivityCount == 0
    }
}
