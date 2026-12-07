import Foundation
import Darwin

/// One private collector invocation; cancellation interrupts a blocked read.
private final class MonitorQueryJob: @unchecked Sendable {
    private let lock = NSLock()
    private var child: Process?
    private var cancelled = false
    func cancel() {
        lock.lock(); cancelled = true; let process = child; lock.unlock()
        if process?.isRunning == true { process?.terminate() }
    }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func run(binary: URL, arguments: [String], limit: Int) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = binary; process.arguments = arguments
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try process.run(); child = process; lock.unlock() } catch { lock.unlock(); throw error }
        defer {
            // Only our own collector child, never a process selected by the user.
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? pipe.fileHandleForReading.close()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw CocoaError(.fileReadUnknown) }
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var data = Data(), eof = false
        while !eof || process.isRunning {
            if isCancelled { throw CancellationError() }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CocoaError(.fileReadUnknown) }
            var item = pollfd(fd: eof ? -1 : fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, 50)
            if ready < 0 { if errno == EINTR { continue }; throw CocoaError(.fileReadUnknown) }
            if ready == 0 { continue }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { eof = true }
            else if count > 0 {
                guard data.count + count <= limit else { throw CocoaError(.fileReadCorruptFile) }
                data.append(contentsOf: buffer.prefix(count))
            } else if errno != EAGAIN && errno != EINTR { throw CocoaError(.fileReadUnknown) }
        }
        if isCancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}
func monitorQuery(binary: URL, arguments: [String], limit: Int = 32768) async throws -> Data {
    let job = MonitorQueryJob()
    return try await withTaskCancellationHandler(operation: {
        try await Task.detached { try job.run(binary: binary, arguments: arguments, limit: limit) }.value
    }, onCancel: { job.cancel() })
}
