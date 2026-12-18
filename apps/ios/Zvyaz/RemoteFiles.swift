import Foundation

struct RemoteFileEntry: Decodable, Identifiable {
    let name: String
    let kind: String
    let size: UInt64?
    let modified: UInt32?
    var id: String { name }
}
struct RemoteFileResponse: Decodable {
    let id: UInt64
    let kind: String
    let path: String?
    let entries: [RemoteFileEntry]?
    let truncated: Bool
    let offset: UInt64
    let size: UInt64
    let data: String?
    let error: String?
}

// Disk access stays off the main actor. Only one 16 KiB block is in memory.
actor LocalTransferFile {
    private var handle: FileHandle?
    private var scopedURL: URL?
    private var directory: URL?
    func openSource(_ url: URL) throws -> UInt64 {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        scopedURL = url
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size >= 0, size <= 1_073_741_824 else { throw CocoaError(.fileReadTooLarge) }
        handle = try FileHandle(forReadingFrom: url)
        return UInt64(size)
    }
    func openDestination(name: String) throws -> URL {
        guard Self.validName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orium-sftp-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
        directory = dir
        let url = dir.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600, .protectionKey: FileProtectionType.complete]) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: url)
        return url
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 && !name.contains("/") && !name.contains("\\") && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
    func read() throws -> Data { try handle?.read(upToCount: 16384) ?? Data() }
    func write(_ data: Data) throws {
        guard let handle, data.count <= 16384 else { throw CocoaError(.fileWriteUnknown) }
        try handle.write(contentsOf: data)
    }
    func close() throws {
        let file = handle; handle = nil
        defer { if let scopedURL { scopedURL.stopAccessingSecurityScopedResource(); self.scopedURL = nil } }
        try file?.close()
    }
    func cleanup() {
        try? close()
        if let directory { try? FileManager.default.removeItem(at: directory); self.directory = nil }
    }
}

struct UploadedRemoteFile {
    let name: String
    let directory: String
    let size: UInt64
    var path: String { directory == "/" ? "/" + name : directory + "/" + name }
}

@MainActor
final class RemoteFilesController: ObservableObject {
    @Published var path = "."
    @Published var hasDirectory = false
    @Published var uploaded: UploadedRemoteFile?
    @Published var activity = ""
    @Published var entries: [RemoteFileEntry] = []
    @Published var truncated = false
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var message: String?
    @Published var download: URL?
    var send: (([String: Any]) -> Bool)?
    private var sequence = UInt64.random(in: 1...UInt64.max/2)
    private var pending: (UInt64, CheckedContinuation<RemoteFileResponse, Error>)?
    private var task: Task<Void, Never>?
    private var cancellation: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var local: LocalTransferFile?
    private var generation = UUID()
    enum Failure: Error { case unavailable, interrupted, rejected(String), invalid }

    func receive(_ response: RemoteFileResponse) {
        guard let (id, continuation) = pending, response.id == id || response.id == 0 else { return }
        pending = nil
        watchdog?.cancel(); watchdog = nil
        if let error = response.error { continuation.resume(throwing: Failure.rejected(error)) }
        else { continuation.resume(returning: response) }
    }
    private func request(_ operation: [String: Any]) async throws -> RemoteFileResponse {
        await cancellation?.value
        try Task.checkCancellation()
        guard cancellation == nil, pending == nil else { throw Failure.unavailable }
        sequence &+= 1
        let id = sequence
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            watchdog = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                guard let self, let (waiting, continuation) = self.pending, waiting == id else { return }
                self.pending = nil; self.watchdog = nil
                continuation.resume(throwing: Failure.rejected("timeout"))
            }
            if send?(["type": "files", "request": ["id": id, "operation": operation]]) != true {
                pending = nil; watchdog?.cancel(); watchdog = nil; continuation.resume(throwing: Failure.unavailable)
            }
        }
    }
    private func cancelRemote() {
        cancellation?.cancel()
        cancellation = nil
        guard let send, !send(["type": "files_cancel"]) else { return }
        // A full command queue must not silently lose a cancellation.
        cancellation = Task { [weak self] in
            for _ in 0..<10 {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if send(["type": "files_cancel"]) {
                    self.cancellation = nil
                    return
                }
            }
            self?.cancellation = nil
            self?.message = L("Cancellation unconfirmed. Check the folder on your computer.")
        }
    }

    func cancel(message: String? = nil, notifyRemote: Bool = true) {
        generation = UUID()
        task?.cancel(); task = nil
        watchdog?.cancel(); watchdog = nil
        if let (_, continuation) = pending { pending = nil; continuation.resume(throwing: Failure.interrupted) }
        if notifyRemote { cancelRemote() }
        if let local { Task { await local.cleanup() }; self.local = nil }
        download = nil; busy = false; progress = 0
        if let message { self.message = message }
    }
    func connectionLost() {
        cancellation?.cancel(); cancellation = nil
        let wasBusy = busy
        hasDirectory = false; entries = []; uploaded = nil
        cancel(message: wasBusy ? L("Transfer interrupted. Check the destination folder and restart the transfer after reconnecting.") : nil, notifyRemote: false)
    }
    private func start(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        // A previous downloaded file is private temporary data, removed before reuse.
        if let local { Task { await local.cleanup() }; self.local = nil }
        download = nil; busy = true; progress = 0; message = nil
        let current = UUID(); generation = current
        task = Task { [weak self] in
            do { try await work() }
            catch {
                guard let self, self.generation == current else { return }
                self.message = Self.describe(error)
                self.cancelRemote()
                if let local = self.local { self.local = nil; await local.cleanup() }
            }
            guard let self, self.generation == current else { return }
            self.busy = false; self.task = nil
        }
    }
    private func refresh(_ destination: String) async throws {
        let response = try await request(["op": "list", "path": destination])
        guard response.kind == "list", let path = response.path, let entries = response.entries, entries.count <= 128,
              Set(entries.map(\.name)).count == entries.count, entries.allSatisfy({ LocalTransferFile.validName($0.name) }) else { throw Failure.invalid }
        try Task.checkCancellation()
        self.path = path; self.entries = entries; self.truncated = response.truncated; self.hasDirectory = true
    }
    func list(_ destination: String? = nil) {
        let destination = destination ?? path
        start { [weak self] in
            guard let self else { return }
            activity = L("Opening folder…")
            try await refresh(destination)
        }
    }
    func childPath(_ name: String) -> String { path == "/" ? "/" + name : path + "/" + name }
    func upload(_ url: URL) {
        guard hasDirectory else { message = L("Open a folder on your computer first."); return }
        let directory = path
        let destination = childPath(url.lastPathComponent)
        start { [weak self] in
            guard let self, LocalTransferFile.validName(url.lastPathComponent) else { throw Failure.invalid }
            uploaded = nil
            activity = L("Uploading to computer: ") + url.lastPathComponent
            let file = LocalTransferFile(); local = file
            let size = try await file.openSource(url)
            let opened = try await request(["op": "upload", "path": destination, "size": size])
            guard opened.kind == "upload", opened.size == size else { throw Failure.invalid }
            var offset: UInt64 = 0
            while offset < size {
                try Task.checkCancellation()
                let bytes = try await file.read()
                guard !bytes.isEmpty, offset + UInt64(bytes.count) <= size else { throw Failure.invalid }
                let response = try await request(["op": "chunk", "data": bytes.base64EncodedString()])
                offset += UInt64(bytes.count)
                guard response.kind == "ack", response.offset == offset, response.size == size else { throw Failure.invalid }
                progress = min(0.99, Double(offset) / Double(max(1, size)))
            }
            guard try await file.read().isEmpty else { throw Failure.invalid }
            let finished = try await request(["op": "finish"])
            try Task.checkCancellation()
            guard finished.kind == "done", finished.offset == size, finished.size == size else { throw Failure.invalid }
            try await file.close(); try Task.checkCancellation(); local = nil; progress = 1
            uploaded = UploadedRemoteFile(name: url.lastPathComponent, directory: directory, size: size)
            message = nil
            do { try await refresh(directory) }
            catch {
                try Task.checkCancellation()
                message = L("File uploaded, but the folder didn’t refresh. See the upload card for the path.")
            }
        }
    }
    func fetchUploaded() {
        guard let uploaded else { return }
        fetch(RemoteFileEntry(name: uploaded.name, kind: "file", size: uploaded.size, modified: nil), directory: uploaded.directory)
    }
    func fetch(_ entry: RemoteFileEntry, directory: String? = nil) {
        let directory = directory ?? path
        let remotePath = directory == "/" ? "/" + entry.name : directory + "/" + entry.name
        start { [weak self] in
            guard let self, entry.kind == "file" else { throw Failure.invalid }
            activity = L("Downloading to iPhone: ") + entry.name
            let file = LocalTransferFile(); local = file
            let url = try await file.openDestination(name: entry.name)
            let opened = try await request(["op": "download", "path": remotePath])
            guard opened.kind == "download", opened.size <= 1_073_741_824 else { throw Failure.invalid }
            let size = opened.size
            var offset: UInt64 = 0
            while true {
                let response = try await request(["op": "next"])
                guard response.size == size else { throw Failure.invalid }
                if response.kind == "done" {
                    guard offset == size, response.offset == size else { throw Failure.invalid }; break
                }
                guard response.kind == "chunk", let text = response.data, let bytes = Data(base64Encoded: text),
                      !bytes.isEmpty, bytes.count <= 16384, response.offset == offset + UInt64(bytes.count), response.offset <= size else { throw Failure.invalid }
                try await file.write(bytes); offset = response.offset
                progress = min(0.99, Double(offset) / Double(max(1, size)))
            }
            try await file.close(); try Task.checkCancellation(); download = url; progress = 1
            message = L("File downloaded. Save it to Files.")
        }
    }
    static func describe(_ error: Error) -> String {
        switch error {
        case Failure.rejected("permission_denied"): return L("The SSH account can’t access this file or folder.")
        case Failure.rejected("not_found"): return L("File or folder not found. Refresh the list.")
        case Failure.rejected("channel_busy"): return L("Close a terminal tab and try again.")
        case Failure.rejected("timeout"): return L("SFTP timed out. Transfer stopped.")
        case Failure.interrupted, is CancellationError: return L("Transfer canceled.")
        default: return L("Check folder permissions and SFTP support.")
        }
    }
}
