import Foundation
import IslandCore

public enum IslandDetectionModule {
    public static let version = IslandCoreModule.version
}

public struct KnownDesktopAI: Hashable, Sendable {
    public let id: String
    public let name: String
    public let company: AICompany
    public let bundleIdentifiers: [String]
    public let appNames: [String]
    public let subtitle: String
    public let quickActionLabel: String

    public init(
        id: String,
        name: String,
        company: AICompany,
        bundleIdentifiers: [String],
        appNames: [String],
        subtitle: String,
        quickActionLabel: String = "切换窗口"
    ) {
        self.id = id
        self.name = name
        self.company = company
        self.bundleIdentifiers = bundleIdentifiers
        self.appNames = appNames
        self.subtitle = subtitle
        self.quickActionLabel = quickActionLabel
    }
}

public struct KnownCLIAgent: Hashable, Sendable {
    public let id: String
    public let name: String
    public let company: AICompany
    public let executableNames: [String]
    public let subtitle: String
    public let isDeepIntegrated: Bool
    public let quickActionLabel: String

    public init(
        id: String,
        name: String,
        company: AICompany,
        executableNames: [String],
        subtitle: String,
        isDeepIntegrated: Bool = false,
        quickActionLabel: String = "聚焦终端"
    ) {
        self.id = id
        self.name = name
        self.company = company
        self.executableNames = executableNames
        self.subtitle = subtitle
        self.isDeepIntegrated = isDeepIntegrated
        self.quickActionLabel = quickActionLabel
    }
}

public enum InstalledAICatalog {
    public static let defaultApplicationDirectories: [String] = [
        "/Applications",
        "/System/Applications",
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications")
            .path
    ]

    public static let defaultCLIDirectories: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin")
            .path,
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".npm-global/bin")
            .path
    ]

    public static let desktopApps: [KnownDesktopAI] = [
        KnownDesktopAI(
            id: "antigravity",
            name: "Antigravity",
            company: .google,
            bundleIdentifiers: [
                "com.google.antigravity",
                "com.google.Antigravity"
            ],
            appNames: ["Antigravity", "Antigravity.app"],
            subtitle: "Google AI IDE",
            quickActionLabel: "切换窗口"
        ),
        KnownDesktopAI(
            id: "chatgpt",
            name: "ChatGPT",
            company: .openai,
            bundleIdentifiers: [
                "com.openai.chat",
                "com.openai.chatgpt"
            ],
            appNames: ["ChatGPT", "ChatGPT.app"],
            subtitle: "OpenAI 桌面端",
            quickActionLabel: "切换窗口"
        ),
        KnownDesktopAI(
            id: "gemini",
            name: "Gemini",
            company: .google,
            bundleIdentifiers: [
                "com.google.Gemini",
                "com.google.gemini"
            ],
            appNames: ["Gemini", "Gemini.app"],
            subtitle: "Google 桌面端",
            quickActionLabel: "切换窗口"
        ),
        KnownDesktopAI(
            id: "claude",
            name: "Claude",
            company: .anthropic,
            bundleIdentifiers: [
                "com.anthropic.claudefordesktop"
            ],
            appNames: ["Claude", "Claude.app"],
            subtitle: "Anthropic 桌面端",
            quickActionLabel: "切换窗口"
        ),
        KnownDesktopAI(
            id: "cursor",
            name: "Cursor",
            company: .custom("Cursor"),
            bundleIdentifiers: [
                "com.todesktop.230313mzl4w4u92"
            ],
            appNames: ["Cursor", "Cursor.app"],
            subtitle: "AI 代码编辑器",
            quickActionLabel: "切换窗口"
        ),
        KnownDesktopAI(
            id: "ollama",
            name: "Ollama",
            company: .ollama,
            bundleIdentifiers: [
                "com.electron.ollama",
                "com.ollama.Ollama"
            ],
            appNames: ["Ollama", "Ollama.app"],
            subtitle: "本地模型服务",
            quickActionLabel: "切换窗口"
        )
    ]

    public static let cliAgents: [KnownCLIAgent] = [
        KnownCLIAgent(
            id: "agy",
            name: "agy CLI",
            company: .google,
            executableNames: ["agy"],
            subtitle: "Antigravity CLI",
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        ),
        KnownCLIAgent(
            id: "codex",
            name: "Codex CLI",
            company: .openai,
            executableNames: ["codex"],
            subtitle: "OpenAI 终端代理",
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        ),
        KnownCLIAgent(
            id: "gemini",
            name: "Gemini CLI",
            company: .google,
            executableNames: ["gemini"],
            subtitle: "Google 终端代理",
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        ),
        KnownCLIAgent(
            id: "ollama",
            name: "Ollama",
            company: .ollama,
            executableNames: ["ollama"],
            subtitle: "本地模型运行中",
            isDeepIntegrated: false,
            quickActionLabel: "查看"
        ),
        KnownCLIAgent(
            id: "openai",
            name: "OpenAI CLI",
            company: .openai,
            executableNames: ["openai"],
            subtitle: "OpenAI 命令行工具",
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        ),
        KnownCLIAgent(
            id: "claude",
            name: "Claude Code",
            company: .anthropic,
            executableNames: ["claude"],
            subtitle: "Anthropic 终端代理",
            isDeepIntegrated: false,
            quickActionLabel: "聚焦终端"
        )
    ]

    public static func matchDesktopApp(
        bundleIdentifier: String?,
        localizedName: String?,
        executableName: String?
    ) -> (entry: KnownDesktopAI, matchedByBundleID: Bool)? {
        if let bundleID = normalizedIdentifier(bundleIdentifier) {
            for entry in desktopApps {
                if entry.bundleIdentifiers.contains(where: { $0.lowercased() == bundleID }) {
                    return (entry, true)
                }
            }
        }

        let candidateNames = [localizedName, executableName]
            .compactMap(normalizedAppName)
        guard !candidateNames.isEmpty else {
            return nil
        }

        for entry in desktopApps {
            let knownNames = Set(entry.appNames.compactMap(normalizedAppName))
            if candidateNames.contains(where: { knownNames.contains($0) }) {
                return (entry, false)
            }
        }

        return nil
    }

    public static func matchCLIAgent(
        executableName: String,
        allowSelfUpdateSuffix: Bool = true
    ) -> KnownCLIAgent? {
        let normalized = allowSelfUpdateSuffix
            ? CLIExecutableNameNormalizer.normalize(executableName)
            : executableName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        guard !normalized.isEmpty else {
            return nil
        }

        for entry in cliAgents {
            if entry.executableNames.contains(where: { $0.lowercased() == normalized }) {
                return entry
            }
        }

        return nil
    }

    public static func installedApplicationNames(
        in directories: [String] = defaultApplicationDirectories
    ) -> Set<String> {
        let fileManager = FileManager.default
        var discovered = Set<String>()

        for directory in directories {
            guard let items = try? fileManager.contentsOfDirectory(atPath: directory) else {
                continue
            }

            for item in items where item.lowercased().hasSuffix(".app") {
                if let match = matchDesktopApp(
                    bundleIdentifier: nil,
                    localizedName: item,
                    executableName: nil
                ) {
                    discovered.insert(match.entry.name)
                }
            }
        }

        return discovered
    }

    public static func installedCLINames(
        in directories: [String] = defaultCLIDirectories
    ) -> Set<String> {
        let fileManager = FileManager.default
        var discovered = Set<String>()

        for directory in directories {
            guard let items = try? fileManager.contentsOfDirectory(atPath: directory) else {
                continue
            }

            for item in items {
                let fullPath = (directory as NSString).appendingPathComponent(item)
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: fullPath, isDirectory: &isDirectory),
                      !isDirectory.boolValue,
                      fileManager.isExecutableFile(atPath: fullPath) else {
                    continue
                }

                if matchCLIAgent(executableName: item, allowSelfUpdateSuffix: false) != nil {
                    discovered.insert(item.lowercased())
                }
            }
        }

        return discovered
    }

    private static func normalizedIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedAppName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".app") {
            value.removeLast(4)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
