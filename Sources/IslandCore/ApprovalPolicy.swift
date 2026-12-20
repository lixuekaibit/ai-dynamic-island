import Foundation

public struct SimilarApprovalRule: Hashable, Codable, Sendable {
    public var toolName: String
    public var commandPrefix: String?

    public init(toolName: String, commandPrefix: String? = nil) {
        self.toolName = toolName
        self.commandPrefix = commandPrefix
    }
}

public struct ApprovalPolicyEngine: Equatable, Sendable {
    public private(set) var rules: [SimilarApprovalRule]

    public init(rules: [SimilarApprovalRule] = []) {
        self.rules = rules
    }

    @discardableResult
    public mutating func addRule(for request: ApprovalRequest) -> SimilarApprovalRule {
        let rule = SimilarApprovalRule(
            toolName: Self.normalizedToolName(request.toolName),
            commandPrefix: Self.normalizedCommandPrefix(for: request)
        )
        if !rules.contains(rule) {
            rules.append(rule)
        }
        return rule
    }

    public func matches(_ request: ApprovalRequest) -> Bool {
        let tool = Self.normalizedToolName(request.toolName)
        let command = Self.normalizedCommandText(request.commandPreview)

        for rule in rules {
            let ruleTool = Self.normalizedToolName(rule.toolName)
            guard ruleTool == tool else { continue }

            guard let rawPrefix = rule.commandPrefix else {
                return true
            }
            let prefix = Self.normalizedCommandText(rawPrefix)
            if prefix.isEmpty {
                return true
            }
            if command == prefix || command.hasPrefix(prefix + " ") {
                return true
            }
        }
        return false
    }

    public func permissionOverrideToken(for request: ApprovalRequest) -> String {
        if let prefix = Self.normalizedCommandPrefix(for: request) {
            return "command(\(prefix))"
        }
        return "tool(\(Self.normalizedToolName(request.toolName)))"
    }

    public static func normalizedCommandPrefix(for request: ApprovalRequest) -> String? {
        guard ApprovalRiskClassifier.isCommandTool(request.toolName) else {
            return nil
        }
        let tokens = Self.normalizedCommandText(request.commandPreview)
            .split(separator: " ")
            .map(String.init)
        guard let first = tokens.first else {
            return nil
        }
        if tokens.count >= 2 && isSubcommandToken(tokens[1]) {
            return "\(first) \(tokens[1])"
        }
        return first
    }

    private static func normalizedToolName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedCommandText(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased() }
            .joined(separator: " ")
    }

    private static func isSubcommandToken(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("-") else {
            return false
        }
        let disallowedCharacters = CharacterSet(charactersIn: "/.:=")
        return token.rangeOfCharacter(from: disallowedCharacters) == nil
    }
}
