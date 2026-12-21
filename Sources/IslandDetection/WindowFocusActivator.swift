import AppKit
import Foundation
import IslandCore

@MainActor
public final class WindowFocusActivator {
    public static let preferredTerminalBundleIdentifiers: [String] = [
        "com.mitchellh.ghostty",
        "com.googlecode.iterm2",
        "com.apple.Terminal",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm"
    ]

    public nonisolated static func terminalBundleIdentifier(for terminalApp: String?) -> String? {
        guard let normalized = terminalApp?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !normalized.isEmpty else {
            return nil
        }

        switch normalized {
        case "ghostty":
            return "com.mitchellh.ghostty"
        case "iterm2", "iterm", "iterm.app":
            return "com.googlecode.iterm2"
        case "terminal", "terminal.app", "apple_terminal":
            return "com.apple.Terminal"
        case "warp", "warpterminal":
            return "dev.warp.Warp-Stable"
        case "wezterm":
            return "com.github.wez.wezterm"
        case "kitty":
            return "net.kovidgoyal.kitty"
        case "vs code", "vscode", "visual studio code":
            return "com.microsoft.VSCode"
        default:
            return nil
        }
    }

    public init() {}

    @discardableResult
    public func focus(agent: AgentInstance) -> Bool {
        if let pid = agent.processIdentifier,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           app.activationPolicy == .regular {
            return app.activate()
        }

        if let bundleID = agent.bundleIdentifier,
           let app = bestRunningApplication(bundleIdentifier: bundleID) {
            return app.activate()
        }

        if agent.source == .agyCLI || agent.source == .cliProcess {
            if let mappedBundleID = Self.terminalBundleIdentifier(for: agent.terminalInfo?.terminalApp),
               let app = bestRunningApplication(bundleIdentifier: mappedBundleID) {
                let activated = app.activate()
                focusMultiplexerPaneIfNeeded(agent.terminalInfo)
                return activated
            }

            for terminalBundleID in Self.preferredTerminalBundleIdentifiers {
                if let app = bestRunningApplication(bundleIdentifier: terminalBundleID) {
                    let activated = app.activate()
                    focusMultiplexerPaneIfNeeded(agent.terminalInfo)
                    return activated
                }
            }
        }

        return false
    }

    private func focusMultiplexerPaneIfNeeded(_ terminalInfo: TerminalSessionInfo?) {
        guard let multiplexer = terminalInfo?.multiplexer?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              let paneID = terminalInfo?.paneID?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !paneID.isEmpty else {
            return
        }

        if multiplexer == "zellij" {
            guard let session = terminalInfo?.multiplexerSession?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !session.isEmpty else {
                return
            }

            Task.detached(priority: .userInitiated) {
                guard let executable = LiveTerminalMetadataResolver.resolveZellijExecutable() else {
                    return
                }
                _ = LiveTerminalMetadataResolver.runCommand(
                    executable: executable,
                    arguments: ["-s", session, "action", "focus-pane-id", paneID],
                    timeout: LiveTerminalMetadataResolver.defaultCommandTimeout
                )
            }
        } else if multiplexer == "tmux" {
            let session = terminalInfo?.multiplexerSession?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let arguments: [String]
            if let session, session.hasPrefix("/") {
                arguments = ["-S", session, "select-pane", "-t", paneID]
            } else {
                arguments = ["select-pane", "-t", paneID]
            }

            Task.detached(priority: .userInitiated) {
                guard let executable = LiveTerminalMetadataResolver.resolveTmuxExecutable() else {
                    return
                }
                _ = LiveTerminalMetadataResolver.runCommand(
                    executable: executable,
                    arguments: arguments,
                    timeout: LiveTerminalMetadataResolver.defaultCommandTimeout
                )
            }
        }
    }

    private func bestRunningApplication(bundleIdentifier: String) -> NSRunningApplication? {
        let candidates = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }

        return candidates.first(where: { $0.activationPolicy == .regular }) ?? candidates.first
    }
}
