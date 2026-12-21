import Foundation
import IslandCore

public enum AgyHookConfigError: Error, LocalizedError, Equatable, Sendable {
    case invalidExistingJSON(URL)
    case invalidHookBridgePath
    case serializationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidExistingJSON(let url):
            return "Existing hooks configuration is not a valid JSON object: \(url.path)"
        case .invalidHookBridgePath:
            return "Hook bridge path must not be empty."
        case .serializationFailed:
            return "Failed to serialize hooks configuration as UTF-8 JSON."
        }
    }
}

public struct AgyHookConfigManager: Sendable {
    public static let hookEntryKey = "ai-dynamic-island"

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/hooks.json")
    }

    public let configURL: URL

    public init(configURL: URL = AgyHookConfigManager.defaultConfigURL) {
        self.configURL = configURL
    }

    public func isInstalled() -> Bool {
        guard let root = try? readExistingRootObject() else {
            return false
        }
        guard let entry = root[Self.hookEntryKey] as? [String: Any] else {
            return false
        }
        return (entry["enabled"] as? Bool) == true
    }

    public func currentApprovalTimeoutSeconds() -> Int? {
        guard let root = try? readExistingRootObject(),
              let entry = root[Self.hookEntryKey] as? [String: Any],
              (entry["enabled"] as? Bool) == true,
              let preToolUseEntries = entry["PreToolUse"] as? [[String: Any]] else {
            return nil
        }

        var fallbackTimeout: Int?
        for matcherEntry in preToolUseEntries {
            guard let hooks = matcherEntry["hooks"] as? [[String: Any]] else {
                continue
            }
            for hook in hooks {
                if let command = hook["command"] as? String,
                   let parsed = Self.extractTimeoutFlag(from: command) {
                    return parsed
                }
                if fallbackTimeout == nil,
                   let hookTimeout = hook["timeout"] as? Int,
                   hookTimeout > 5 {
                    fallbackTimeout = hookTimeout - 5
                }
            }
        }

        return fallbackTimeout
    }

    public func currentApprovalMode() -> ApprovalManagementMode? {
        guard let root = try? readExistingRootObject(),
              let entry = root[Self.hookEntryKey] as? [String: Any],
              (entry["enabled"] as? Bool) == true,
              let preToolUseEntries = entry["PreToolUse"] as? [[String: Any]] else {
            return nil
        }

        for matcherEntry in preToolUseEntries {
            guard let hooks = matcherEntry["hooks"] as? [[String: Any]] else {
                continue
            }
            for hook in hooks {
                if let command = hook["command"] as? String,
                   let parsed = Self.extractModeFlag(from: command) {
                    return parsed
                }
            }
        }
        return nil
    }

    public func hasUniversalPreToolUseMatcher() -> Bool {
        guard let root = try? readExistingRootObject(),
              let entry = root[Self.hookEntryKey] as? [String: Any],
              (entry["enabled"] as? Bool) == true,
              let preToolUseEntries = entry["PreToolUse"] as? [[String: Any]] else {
            return false
        }
        return preToolUseEntries.contains { matcherEntry in
            let matcher = (matcherEntry["matcher"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return matcher == "*" || matcher.isEmpty
        }
    }

    public func previewMergedJSON(
        hookBridgePath: String,
        approvalTimeoutSeconds: Int = 115,
        approvalMode: ApprovalManagementMode = .smartManaged
    ) throws -> String {
        let trimmedPath = hookBridgePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw AgyHookConfigError.invalidHookBridgePath
        }

        var root = try readExistingRootObject()
        root[Self.hookEntryKey] = Self.hookConfiguration(
            hookBridgePath: trimmedPath,
            approvalTimeoutSeconds: approvalTimeoutSeconds,
            approvalMode: approvalMode
        )
        return try serializeJSON(root)
    }

    @discardableResult
    public func install(
        hookBridgePath: String,
        approvalTimeoutSeconds: Int = 115,
        approvalMode: ApprovalManagementMode = .smartManaged
    ) throws -> URL? {
        let mergedJSON = try previewMergedJSON(
            hookBridgePath: hookBridgePath,
            approvalTimeoutSeconds: approvalTimeoutSeconds,
            approvalMode: approvalMode
        )
        guard let mergedData = mergedJSON.data(using: .utf8) else {
            throw AgyHookConfigError.serializationFailed
        }

        let fileManager = FileManager.default
        let parentDirectory = configURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        var backupURL: URL?
        if fileManager.fileExists(atPath: configURL.path) {
            let candidate = makeBackupURL()
            try fileManager.copyItem(at: configURL, to: candidate)
            backupURL = candidate
        }

        try mergedData.write(to: configURL, options: [.atomic])
        return backupURL
    }

    public func uninstall() throws {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return
        }

        var root = try readExistingRootObject()
        guard root[Self.hookEntryKey] != nil else {
            return
        }

        root.removeValue(forKey: Self.hookEntryKey)
        let updatedJSON = try serializeJSON(root)
        guard let updatedData = updatedJSON.data(using: .utf8) else {
            throw AgyHookConfigError.serializationFailed
        }

        try updatedData.write(to: configURL, options: [.atomic])
    }

    private func readExistingRootObject() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return [:]
        }

        let data = try Data(contentsOf: configURL)
        if let raw = String(data: data, encoding: .utf8),
           raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [:]
        }

        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw AgyHookConfigError.invalidExistingJSON(configURL)
        }

        return dictionary
    }

    private func serializeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        guard let string = String(data: data, encoding: .utf8) else {
            throw AgyHookConfigError.serializationFailed
        }
        return string + "\n"
    }

    private func makeBackupURL(now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let timestamp = formatter.string(from: now)

        let directory = configURL.deletingLastPathComponent()
        let baseName = configURL.lastPathComponent
        let fileManager = FileManager.default

        var candidate = directory.appendingPathComponent("\(baseName).\(timestamp).bak")
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName).\(timestamp)-\(suffix).bak")
            suffix += 1
        }
        return candidate
    }

    private static func hookConfiguration(
        hookBridgePath: String,
        approvalTimeoutSeconds: Int,
        approvalMode: ApprovalManagementMode
    ) -> [String: Any] {
        let quotedBridge = shellQuote(hookBridgePath)
        let clampedTimeout = max(30, min(1800, approvalTimeoutSeconds))

        return [
            "enabled": true,
            "SessionStart": [
                [
                    "type": "command",
                    "command": "\(quotedBridge) agy-hook --event SessionStart",
                    "timeout": 5
                ]
            ],
            "PreInvocation": [
                [
                    "type": "command",
                    "command": "\(quotedBridge) agy-hook --event PreInvocation",
                    "timeout": 5
                ]
            ],
            "PreToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "type": "command",
                            "command": "\(quotedBridge) agy-hook --event PreToolUse --timeout \(clampedTimeout) --mode \(approvalMode.rawValue)",
                            "timeout": clampedTimeout + 5
                        ]
                    ]
                ]
            ],
            "PostToolUse": [
                [
                    "matcher": "*",
                    "hooks": [
                        [
                            "type": "command",
                            "command": "\(quotedBridge) agy-hook --event PostToolUse",
                            "timeout": 5
                        ]
                    ]
                ]
            ],
            "PostInvocation": [
                [
                    "type": "command",
                    "command": "\(quotedBridge) agy-hook --event PostInvocation",
                    "timeout": 5
                ]
            ],
            "Stop": [
                [
                    "type": "command",
                    "command": "\(quotedBridge) agy-hook --event Stop",
                    "timeout": 5
                ]
            ]
        ]
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func extractTimeoutFlag(from command: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"--timeout(?:=|\s+)(\d+)"#) else {
            return nil
        }
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        guard let match = regex.firstMatch(in: command, range: range),
              let valueRange = Range(match.range(at: 1), in: command),
              let seconds = Int(command[valueRange]),
              seconds > 0 else {
            return nil
        }
        return seconds
    }

    private static func extractModeFlag(from command: String) -> ApprovalManagementMode? {
        guard let regex = try? NSRegularExpression(pattern: #"--mode(?:=|\s+)([a-zA-Z0-9_-]+)"#) else {
            return nil
        }
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        guard let match = regex.firstMatch(in: command, range: range),
              let valueRange = Range(match.range(at: 1), in: command) else {
            return nil
        }
        let raw = String(command[valueRange]).lowercased()
        return ApprovalManagementMode(rawValue: raw)
    }
}
