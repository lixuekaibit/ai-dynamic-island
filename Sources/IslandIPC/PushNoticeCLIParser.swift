import Foundation
import IslandCore

public struct PushNoticeRequest: Equatable, Sendable {
    public let socketPath: String
    public let notice: ExtensionNotice

    public init(socketPath: String, notice: ExtensionNotice) {
        self.socketPath = socketPath
        self.notice = notice
    }
}

public enum PushNoticeCLIError: LocalizedError, Equatable, Sendable {
    case missingTitle
    case missingBody
    case unknownOption(String)
    case missingValue(String)
    case invalidPriority(String)
    case invalidStyle(String)

    public var errorDescription: String? {
        switch self {
        case .missingTitle:
            return "Missing required option: --title"
        case .missingBody:
            return "Missing required notice body: provide --body or non-empty stdin."
        case .unknownOption(let option):
            return "Unknown option: \(option)"
        case .missingValue(let option):
            return "Missing value for option: \(option)"
        case .invalidPriority(let value):
            return "Invalid --priority value: \(value). Expected one of: normal, high, urgent."
        case .invalidStyle(let value):
            return "Invalid --style value: \(value). Expected one of: info, completion, warning, error."
        }
    }
}

public enum PushNoticeCLIParser {
    private static let valueFlags: Set<String> = [
        "--id",
        "--source",
        "--title",
        "--body",
        "--badge",
        "--company",
        "--priority",
        "--style",
        "--action-label",
        "--action-payload",
        "--socket"
    ]

    private static let boolFlags: Set<String> = [
        "--auto-expand",
        "--no-auto-expand",
        "--persist",
        "--stdin"
    ]

    private struct ParsedOptions {
        var values: [String: String] = [:]
        var autoExpand = true
        var persistUntilDismissed = false
        var readStdin = false
    }

    public static func shouldReadStdin(arguments: [String], stdinIsTTY: Bool) -> Bool {
        guard let parsed = try? parseOptions(arguments) else {
            return false
        }
        if parsed.readStdin {
            return true
        }
        if let rawBody = parsed.values["--body"] {
            return rawBody.trimmingCharacters(in: .whitespacesAndNewlines) == "-"
        }
        return !stdinIsTTY
    }

    public static func parse(
        arguments: [String],
        stdinBody: String? = nil,
        defaultSocketPath: String = IslandPaths.defaultSocketPath,
        now: Date = Date()
    ) throws -> PushNoticeRequest {
        let parsed = try parseOptions(arguments)

        guard let title = nonEmpty(parsed.values["--title"]) else {
            throw PushNoticeCLIError.missingTitle
        }

        let trimmedBody = nonEmpty(parsed.values["--body"])
        let trimmedStdin = nonEmpty(stdinBody)
        let body: String
        if parsed.readStdin || trimmedBody == "-" {
            guard let trimmedStdin else {
                throw PushNoticeCLIError.missingBody
            }
            body = trimmedStdin
        } else if let trimmedBody {
            body = trimmedBody
        } else if let trimmedStdin {
            body = trimmedStdin
        } else {
            throw PushNoticeCLIError.missingBody
        }

        let id = nonEmpty(parsed.values["--id"]) ?? UUID().uuidString
        let source = nonEmpty(parsed.values["--source"]) ?? "external-cli"
        let badgeText = nonEmpty(parsed.values["--badge"])
        let company = parseCompany(parsed.values["--company"])
        let priority = try parsePriority(parsed.values["--priority"])
        let style = try parseStyle(parsed.values["--style"])
        let actionLabel = nonEmpty(parsed.values["--action-label"])
        let actionPayload = nonEmpty(parsed.values["--action-payload"])
        let socketPath = nonEmpty(parsed.values["--socket"]) ?? defaultSocketPath

        let notice = ExtensionNotice(
            id: id,
            source: source,
            title: title,
            body: body,
            badgeText: badgeText,
            company: company,
            priority: priority,
            style: style,
            autoExpand: parsed.autoExpand,
            persistUntilDismissed: parsed.persistUntilDismissed,
            createdAt: now,
            actionLabel: actionLabel,
            actionPayload: actionPayload
        )
        return PushNoticeRequest(socketPath: socketPath, notice: notice)
    }

    private static func parseOptions(_ arguments: [String]) throws -> ParsedOptions {
        var result = ParsedOptions()
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if let equalsIndex = arg.firstIndex(of: "=") {
                let key = String(arg[..<equalsIndex])
                let value = String(arg[arg.index(after: equalsIndex)...])
                guard valueFlags.contains(key) else {
                    throw PushNoticeCLIError.unknownOption(key)
                }
                result.values[key] = value
                index += 1
                continue
            }

            if boolFlags.contains(arg) {
                switch arg {
                case "--auto-expand":
                    result.autoExpand = true
                case "--no-auto-expand":
                    result.autoExpand = false
                case "--persist":
                    result.persistUntilDismissed = true
                case "--stdin":
                    result.readStdin = true
                default:
                    break
                }
                index += 1
                continue
            }

            if valueFlags.contains(arg) {
                guard index + 1 < arguments.count else {
                    throw PushNoticeCLIError.missingValue(arg)
                }
                result.values[arg] = arguments[index + 1]
                index += 2
                continue
            }

            throw PushNoticeCLIError.unknownOption(arg)
        }
        return result
    }

    private static func parseCompany(_ raw: String?) -> AICompany {
        guard let trimmed = nonEmpty(raw) else {
            return .custom("提醒")
        }
        switch trimmed.lowercased() {
        case "google":
            return .google
        case "openai":
            return .openai
        case "anthropic":
            return .anthropic
        case "ollama":
            return .ollama
        default:
            return .custom(trimmed)
        }
    }

    private static func parsePriority(_ raw: String?) throws -> NoticePriority {
        guard let trimmed = nonEmpty(raw) else {
            return .high
        }
        guard let priority = NoticePriority(rawValue: trimmed.lowercased()) else {
            throw PushNoticeCLIError.invalidPriority(trimmed)
        }
        return priority
    }

    private static func parseStyle(_ raw: String?) throws -> NoticeStyle {
        guard let trimmed = nonEmpty(raw) else {
            return .info
        }
        guard let style = NoticeStyle(rawValue: trimmed.lowercased()) else {
            throw PushNoticeCLIError.invalidStyle(trimmed)
        }
        return style
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
