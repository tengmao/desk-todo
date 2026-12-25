import Foundation

public struct FolderSync: Sendable {
    public let directory: URL
    public let deviceID: UUID

    public init(directory: URL, deviceID: UUID) {
        self.directory = directory
        self.deviceID = deviceID
    }

    public func exchange(with store: TodoStore, pruneExpiredTrashAt date: Date? = nil) throws {
        let manager = FileManager.default
        let inICloud = manager.isUbiquitousItem(at: directory)
        let statusKey = URLResourceKey.ubiquitousItemDownloadingStatusKey
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [statusKey])
        var states: [SyncState] = []
        var previouslyPublished: SyncState?
        var needsVersionUpgrade = false
        let ownFile = directory.appendingPathComponent(Self.prefix + deviceID.uuidString + ".json")

        for entry in files {
            let name = entry.lastPathComponent
            let isPlaceholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            let logicalName = isPlaceholder ? String(name.dropFirst().dropLast(".icloud".count)) : name
            guard logicalName.hasPrefix(Self.prefix), logicalName.hasSuffix(".json"),
                  let id = UUID(uuidString: String(logicalName.dropFirst(Self.prefix.count).dropLast(5)))
            else { continue }

            let file = directory.appendingPathComponent(logicalName)
            let status = try? file.resourceValues(forKeys: [statusKey]).ubiquitousItemDownloadingStatus
            // `.downloaded` is a stale local copy; automatic expiry must wait for known updates.
            // `.current` only promises the newest version known to this device, not global delivery.
            if isPlaceholder || status == .notDownloaded || (date != nil && status == .downloaded) {
                try manager.startDownloadingUbiquitousItem(at: file)
                throw SyncFileError.downloading
            }

            let payload = try inICloud ? coordinatedRead(file) : Data(contentsOf: file)
            guard let document = try? JSONDecoder().decode(Document.self, from: payload),
                  (1...2).contains(document.version), document.state.deviceID == id,
                  document.state.clock >= 0 && document.state.clock < Int64.max / 2
            else { throw SyncFileError.invalidFile(logicalName) }

            states.append(document.state)
            if id == deviceID {
                previouslyPublished = document.state
                needsVersionUpgrade = document.version < 2
            }
        }

        let merged = try store.exchangeSyncState(deviceID: deviceID, remote: states, pruneExpiredTrashAt: date)
        if merged != previouslyPublished || needsVersionUpgrade {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            // Older binaries reject v2 instead of mistaking trashed tasks for active work.
            let data = try encoder.encode(Document(version: 2, state: merged))
            if inICloud {
                try coordinatedWrite(data, to: ownFile, replacing: previouslyPublished != nil)
            } else {
                try data.write(to: ownFile, options: .atomic)
            }
        }
    }

    private static let prefix = "DeskTodo-"

    private struct Document: Codable {
        let version: Int
        let state: SyncState
    }

    private func coordinatedRead(_ url: URL) throws -> Data {
        var result: Result<Data, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result { try Data(contentsOf: file) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SyncFileError.unavailable }
        return try result.get()
    }

    private func coordinatedWrite(_ data: Data, to url: URL, replacing: Bool) throws {
        var result: Result<Void, Error>?
        var coordinationError: NSError?
        let options: NSFileCoordinator.WritingOptions = replacing ? .forReplacing : []
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinationError) { file in
            result = Result { try data.write(to: file, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SyncFileError.unavailable }
        try result.get()
    }
}

private enum SyncFileError: LocalizedError {
    case downloading
    case invalidFile(String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .downloading: return "正在从 iCloud Drive 下载同步文件。"
        case .invalidFile(let name): return "同步文件无法读取：\(name)"
        case .unavailable: return "同步文件暂时无法访问。"
        }
    }
}
