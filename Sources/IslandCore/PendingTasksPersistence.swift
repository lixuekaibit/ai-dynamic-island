import Foundation

public struct PersistedPendingTasksSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var savedAt: Date
    public var activeApprovalsAtSave: [ApprovalRequest]
    public var retainedApprovals: [RetainedApprovalTask]
    public var extensionNotices: [ExtensionNotice]
    public var savedApprovalRules: [SimilarApprovalRule]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case savedAt
        case activeApprovalsAtSave
        case retainedApprovals
        case extensionNotices
        case savedApprovalRules
    }

    public init(
        schemaVersion: Int = 1,
        savedAt: Date = Date(),
        activeApprovalsAtSave: [ApprovalRequest] = [],
        retainedApprovals: [RetainedApprovalTask] = [],
        extensionNotices: [ExtensionNotice] = [],
        savedApprovalRules: [SimilarApprovalRule] = []
    ) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.activeApprovalsAtSave = activeApprovalsAtSave
        self.retainedApprovals = retainedApprovals
        self.extensionNotices = extensionNotices
        self.savedApprovalRules = savedApprovalRules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.savedAt = try container.decode(Date.self, forKey: .savedAt)
        self.activeApprovalsAtSave = try container.decode([ApprovalRequest].self, forKey: .activeApprovalsAtSave)
        self.retainedApprovals = try container.decode([RetainedApprovalTask].self, forKey: .retainedApprovals)
        self.extensionNotices = try container.decode([ExtensionNotice].self, forKey: .extensionNotices)
        self.savedApprovalRules = try container.decodeIfPresent(
            [SimilarApprovalRule].self,
            forKey: .savedApprovalRules
        ) ?? []
    }
}

public struct PendingTasksPersistence: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = URL(fileURLWithPath: IslandPaths.pendingTasksFilePath)) {
        self.fileURL = fileURL
    }

    public func save(_ snapshot: PersistedPendingTasksSnapshot) throws {
        let parentURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            try container.encode(style.format(date))
        }

        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func load() -> PersistedPendingTasksSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = try? fractionalStyle.parse(raw) {
                return date
            }
            let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            if let date = try? standardStyle.parse(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(raw)"
            )
        }

        return try? decoder.decode(PersistedPendingTasksSnapshot.self, from: data)
    }

    public func clear() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
