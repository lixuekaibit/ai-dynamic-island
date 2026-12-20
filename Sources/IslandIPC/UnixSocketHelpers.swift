import Darwin
import Foundation

public enum IslandSocketError: Error, Equatable, Sendable {
    case socketPathTooLong
    case connectionFailed(Int32)
    case writeFailed(Int32)
    case readFailed(Int32)
    case timedOut
    case unexpectedResponse
    case invalidPayload
}

extension IslandSocketError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong:
            return "Unix socket path exceeds macOS sun_path limit."
        case .connectionFailed(let code):
            return "Unix socket connection failed (\(code)): \(String(cString: strerror(code)))"
        case .writeFailed(let code):
            return "Unix socket write failed (\(code)): \(String(cString: strerror(code)))"
        case .readFailed(let code):
            return "Unix socket read failed (\(code)): \(String(cString: strerror(code)))"
        case .timedOut:
            return "Unix socket operation timed out."
        case .unexpectedResponse:
            return "Received unexpected response from Unix socket server."
        case .invalidPayload:
            return "Invalid IPC payload."
        }
    }
}

enum UnixSocketIO {
    static let maxLineBytes = 4 * 1024 * 1024

    static func makeSockAddr(path: String) throws -> sockaddr_un {
        let utf8 = Array(path.utf8)
        var address = sockaddr_un()
        let maxPathBytes = MemoryLayout.size(ofValue: address.sun_path)
        guard !utf8.isEmpty, utf8.count < maxPathBytes else {
            throw IslandSocketError.socketPathTooLong
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        return address
    }

    static func disableSigPipe(fd: Int32) {
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setNonBlocking(fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0 else { return }
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    static func monotonicNowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func deadlineNanos(after interval: TimeInterval) -> UInt64 {
        guard interval.isFinite else {
            return interval > 0 ? UInt64.max : monotonicNowNanos()
        }
        let clamped = max(0, interval)
        let maxInterval = Double(UInt64.max) / 1_000_000_000
        if clamped >= maxInterval {
            return UInt64.max
        }
        let delta = UInt64(clamped * 1_000_000_000)
        let now = monotonicNowNanos()
        let (sum, overflow) = now.addingReportingOverflow(delta)
        return overflow ? UInt64.max : sum
    }

    static func remainingMilliseconds(until deadline: UInt64) -> Int32 {
        let now = monotonicNowNanos()
        guard now < deadline else { return 0 }
        let remainingNanos = deadline - now
        let ms = (remainingNanos + 999_999) / 1_000_000
        return Int32(min(ms, UInt64(Int32.max)))
    }

    static func createStreamSocket() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IslandSocketError.connectionFailed(errno)
        }
        disableSigPipe(fd: fd)
        return fd
    }

    static func connect(path: String, timeout: TimeInterval) throws -> Int32 {
        var address = try makeSockAddr(path: path)
        let fd = try createStreamSocket()
        setNonBlocking(fd: fd)

        let connectResult: Int32 = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                Darwin.connect(fd, sockAddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if connectResult == 0 {
            return fd
        }

        let initialErr = errno
        guard initialErr == EINPROGRESS || initialErr == EAGAIN else {
            Darwin.close(fd)
            throw IslandSocketError.connectionFailed(initialErr)
        }

        let deadline = deadlineNanos(after: timeout)
        while true {
            let waitMs = remainingMilliseconds(until: deadline)
            if waitMs == 0 {
                Darwin.close(fd)
                throw IslandSocketError.timedOut
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pollResult = Darwin.poll(&pfd, 1, waitMs)
            if pollResult < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                Darwin.close(fd)
                throw IslandSocketError.connectionFailed(err)
            }
            if pollResult == 0 {
                Darwin.close(fd)
                throw IslandSocketError.timedOut
            }

            var socketError: Int32 = 0
            var errorLength = socklen_t(MemoryLayout<Int32>.size)
            let optResult = getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLength)
            if optResult < 0 {
                let err = errno
                Darwin.close(fd)
                throw IslandSocketError.connectionFailed(err)
            }
            if socketError != 0 {
                Darwin.close(fd)
                throw IslandSocketError.connectionFailed(socketError)
            }
            return fd
        }
    }

    static func writeAll(fd: Int32, data: Data, timeout: TimeInterval) throws {
        let deadline = deadlineNanos(after: timeout)
        var offset = 0

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while offset < rawBuffer.count {
                let pointer = base.advanced(by: offset)
                let remaining = rawBuffer.count - offset
                let sent = Darwin.send(fd, pointer, remaining, 0)
                if sent > 0 {
                    offset += sent
                    continue
                }
                if sent == 0 {
                    throw IslandSocketError.writeFailed(EPIPE)
                }

                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    let waitMs = remainingMilliseconds(until: deadline)
                    if waitMs == 0 {
                        throw IslandSocketError.timedOut
                    }
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollResult = Darwin.poll(&pfd, 1, waitMs)
                    if pollResult < 0 {
                        let pollErr = errno
                        if pollErr == EINTR {
                            continue
                        }
                        throw IslandSocketError.writeFailed(pollErr)
                    }
                    if pollResult == 0 {
                        throw IslandSocketError.timedOut
                    }
                    continue
                }
                throw IslandSocketError.writeFailed(err)
            }
        }
    }

    static func readLine(
        fd: Int32,
        buffer: inout Data,
        timeout: TimeInterval,
        maxBytes: Int = maxLineBytes
    ) throws -> Data? {
        let deadline = deadlineNanos(after: timeout)
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            if let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newlineIndex])
                let nextIndex = buffer.index(after: newlineIndex)
                buffer.removeSubrange(buffer.startIndex..<nextIndex)
                return line
            }

            if buffer.count > maxBytes {
                throw IslandSocketError.invalidPayload
            }

            let waitMs = remainingMilliseconds(until: deadline)
            if waitMs == 0 {
                throw IslandSocketError.timedOut
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pollResult = Darwin.poll(&pfd, 1, waitMs)
            if pollResult < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                throw IslandSocketError.readFailed(err)
            }
            if pollResult == 0 {
                throw IslandSocketError.timedOut
            }

            let received = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.recv(fd, base, rawBuffer.count, 0)
            }

            if received > 0 {
                buffer.append(contentsOf: chunk[0..<received])
                continue
            }
            if received == 0 {
                if buffer.isEmpty {
                    return nil
                }
                let trailing = buffer
                buffer.removeAll(keepingCapacity: false)
                return trailing
            }

            let err = errno
            if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
                continue
            }
            throw IslandSocketError.readFailed(err)
        }
    }
}
