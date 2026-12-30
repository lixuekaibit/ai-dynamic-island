import Foundation
import XCTest
@testable import IslandCore

final class AgyPermissionSettingsTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "agy-perm-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeJSON(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
    }

    // MARK: - 1. AgyPermissionMode Parsing

    func testPermissionModeParsingAllAliases() {
        XCTAssertEqual(AgyPermissionMode.bypassPermissions.rawValue, "bypass-permissions")

        for raw in ["default", "request-review", "request_review", "requestreview", "  REQUEST-REVIEW  "] {
            XCTAssertEqual(AgyPermissionMode.parse(raw), .defaultMode, "raw=\(raw)")
        }
        for raw in ["accept-edits", "acceptedits", "accept_edits", "auto-edit", "auto_edit", "autoedit"] {
            XCTAssertEqual(AgyPermissionMode.parse(raw), .acceptEdits, "raw=\(raw)")
        }
        XCTAssertEqual(AgyPermissionMode.parse("auto"), .auto)
        XCTAssertEqual(AgyPermissionMode.parse("plan"), .plan)
        XCTAssertEqual(AgyPermissionMode.proceedInSandbox.rawValue, "proceed-in-sandbox")
        for raw in ["proceed-in-sandbox", "proceed_in_sandbox", "proceedinsandbox", "  PROCEED-IN-SANDBOX  "] {
            XCTAssertEqual(AgyPermissionMode.parse(raw), .proceedInSandbox, "raw=\(raw)")
        }

        for raw in [
            "bypass-permissions",
            "bypasspermissions",
            "bypass_permissions",
            "turbo",
            "yolo",
            "dontask",
            "dont-ask",
            "dont_ask",
            "always-proceed",
            "always_proceed",
            "  YOLO  "
        ] {
            XCTAssertEqual(AgyPermissionMode.parse(raw), .bypassPermissions, "raw=\(raw)")
        }

        XCTAssertEqual(AgyPermissionMode.parse("something-unknown"), .unknown)
    }

    // MARK: - 2. Terminal Sandbox Parsing & Merging

    func testTerminalSandboxParsingShapesAndSpecificity() {
        // Default init leaves terminalSandboxEnabled nil.
        XCTAssertNil(AgyPermissionSettings().terminalSandboxEnabled)

        let topEnable = AgyPermissionSettings.parse(data: Data(#"{"enableTerminalSandbox": false}"#.utf8))
        XCTAssertEqual(topEnable.terminalSandboxEnabled, false)

        let topBool = AgyPermissionSettings.parse(data: Data(#"{"terminalSandbox": true}"#.utf8))
        XCTAssertEqual(topBool.terminalSandboxEnabled, true)

        let topDict = AgyPermissionSettings.parse(data: Data(#"{"terminalSandbox": {"enabled": false}}"#.utf8))
        XCTAssertEqual(topDict.terminalSandboxEnabled, false)

        let topSandboxBool = AgyPermissionSettings.parse(data: Data(#"{"sandbox": true}"#.utf8))
        XCTAssertEqual(topSandboxBool.terminalSandboxEnabled, true)

        let topSandboxDict = AgyPermissionSettings.parse(data: Data(#"{"sandbox": {"enabled": false}}"#.utf8))
        XCTAssertEqual(topSandboxDict.terminalSandboxEnabled, false)

        // Numeric 0/1 must not be misinterpreted as JSON Bool.
        let numericSandbox = AgyPermissionSettings.parse(data: Data(#"{"enableTerminalSandbox": 1, "sandbox": {"enabled": 0}}"#.utf8))
        XCTAssertNil(numericSandbox.terminalSandboxEnabled)

        // permissions overrides userSettings overrides top-level.
        let layered = AgyPermissionSettings.parse(data: Data("""
        {
          "enableTerminalSandbox": true,
          "userSettings": {
            "terminalSandbox": {"enabled": true},
            "permissions": {
              "sandbox": false
            }
          }
        }
        """.utf8))
        XCTAssertEqual(layered.terminalSandboxEnabled, false)

        let permsOverride = AgyPermissionSettings.parse(data: Data("""
        {
          "enableTerminalSandbox": false,
          "userSettings": {
            "enableTerminalSandbox": false,
            "permissions": {
              "enableTerminalSandbox": false
            }
          },
          "permissions": {
            "sandbox": {"enabled": true}
          }
        }
        """.utf8))
        XCTAssertEqual(permsOverride.terminalSandboxEnabled, true)
    }

    func testAdditionalPermissionJSONShapes() {
        let userSettingsJSON = """
        {
          "userSettings": {
            "approvalMode": "turbo",
            "globalPermissionGrants": ["command(git status)", "read_file(/tmp/docs/*)"],
            "permissions": {
              "allow": ["mcp(github/*)"],
              "ask": ["command(git push)"],
              "deny": ["command(rm -rf)"]
            }
          },
          "globalPermissionGrants": {
            "allow": ["command(swift test)"],
            "ask": ["command(gh pr create)"],
            "deny": ["write_file(/etc/*)"]
          },
          "allow": ["read_url(example.com)"],
          "ask": ["command(curl)"],
          "deny": ["command(sudo)"]
        }
        """

        let settings = AgyPermissionSettings.parse(data: Data(userSettingsJSON.utf8))
        XCTAssertEqual(settings.permissionMode, .bypassPermissions)
        XCTAssertTrue(settings.allow.contains("command(git status)"))
        XCTAssertTrue(settings.allow.contains("read_file(/tmp/docs/*)"))
        XCTAssertTrue(settings.allow.contains("mcp(github/*)"))
        XCTAssertTrue(settings.allow.contains("command(swift test)"))
        XCTAssertTrue(settings.allow.contains("read_url(example.com)"))
        XCTAssertTrue(settings.ask.contains("command(git push)"))
        XCTAssertTrue(settings.ask.contains("command(gh pr create)"))
        XCTAssertTrue(settings.ask.contains("command(curl)"))
        XCTAssertTrue(settings.deny.contains("command(rm -rf)"))
        XCTAssertTrue(settings.deny.contains("write_file(/etc/*)"))
        XCTAssertTrue(settings.deny.contains("command(sudo)"))

        let modeFallbackJSON = """
        {
          "userSettings": {
            "mode": "always_proceed"
          }
        }
        """
        XCTAssertEqual(AgyPermissionSettings.parse(data: Data(modeFallbackJSON.utf8)).permissionMode, .bypassPermissions)

        let defaultModeJSON = """
        {
          "userSettings": {
            "defaultMode": "auto_edit"
          }
        }
        """
        XCTAssertEqual(AgyPermissionSettings.parse(data: Data(defaultModeJSON.utf8)).permissionMode, .acceptEdits)
    }

    // MARK: - 3. Multi-Scope loadMerged

    func testDefaultURLsPointUnderHomeDirectory() {
        let home = NSHomeDirectory()
        XCTAssertEqual(AgyPermissionSettings.defaultGlobalSettingsURL.path, "\(home)/.gemini/antigravity-cli/settings.json")
        XCTAssertEqual(AgyPermissionSettings.defaultSharedConfigURL.path, "\(home)/.gemini/config/config.json")
        XCTAssertEqual(AgyPermissionSettings.defaultProjectsDirectoryURL.path, "\(home)/.gemini/config/projects")
    }

    func testLoadMergedOrderMatchingProjectsAndAllWorkspaceScopes() throws {
        let root = try makeTempDirectory(prefix: "agy-merge")
        defer { try? FileManager.default.removeItem(at: root) }

        let sharedURL = root.appendingPathComponent("config/config.json")
        let globalDir = root.appendingPathComponent("global")
        let globalURL = globalDir.appendingPathComponent("settings.json")
        let globalLocalURL = globalDir.appendingPathComponent("settings.local.json")
        let projectsDir = root.appendingPathComponent("projects")
        let workspace = root.appendingPathComponent("ws/my-repo", isDirectory: true)
        let workspacePrefixSibling = root.appendingPathComponent("ws/my-repo-other", isDirectory: true)
        let workspaceSubdir = workspace.appendingPathComponent("Sources", isDirectory: true)

        try FileManager.default.createDirectory(at: workspaceSubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspacePrefixSibling, withIntermediateDirectories: true)

        // (a) Shared config
        try writeJSON("""
        {
          "enableTerminalSandbox": true,
          "userSettings": {
            "permissionMode": "plan",
            "globalPermissionGrants": ["command(pwd)"]
          }
        }
        """, to: sharedURL)

        // (b) Global settings + sibling settings.local.json
        try writeJSON("""
        {
          "permissions": {
            "defaultMode": "default",
            "allow": ["command(ls)"]
          }
        }
        """, to: globalURL)
        try writeJSON("""
        {
          "enableTerminalSandbox": false,
          "permissions": {
            "defaultMode": "accept-edits",
            "allow": ["command(git status)"]
          }
        }
        """, to: globalLocalURL)

        // (c) Projects directory: matching parent, matching metadata exact, unrelated, and prefix-collision sibling
        try writeJSON("""
        {
          "projectRoot": "\(root.appendingPathComponent("ws").path)",
          "allow": ["command(swift build)"]
        }
        """, to: projectsDir.appendingPathComponent("01-parent.json"))
        try writeJSON("""
        {
          "metadata": {
            "workspacePaths": ["\(workspace.path)"]
          },
          "permissions": {
            "defaultMode": "auto",
            "allow": ["command(swift test)"]
          }
        }
        """, to: projectsDir.appendingPathComponent("02-exact.json"))
        try writeJSON("""
        {
          "workspacePath": "/tmp/completely-unrelated-project-\(UUID().uuidString)",
          "allow": ["command(curl evil.com)"],
          "deny": ["command(ls)"]
        }
        """, to: projectsDir.appendingPathComponent("03-unrelated.json"))
        try writeJSON("""
        {
          "path": "\(workspacePrefixSibling.path)",
          "allow": ["command(echo sibling-should-not-load)"]
        }
        """, to: projectsDir.appendingPathComponent("04-sibling.json"))
        try writeJSON("""
        {
          "project": {
            "cwd": "\(workspace.path)"
          },
          "allow": ["command(git log)"]
        }
        """, to: projectsDir.appendingPathComponent("05-project-cwd.json"))

        // (d) All 6 workspace files
        try writeJSON("""
        {"permissions": {"allow": ["command(ws-gemini)"]}}
        """, to: workspace.appendingPathComponent(".gemini/settings.json"))
        try writeJSON("""
        {"permissions": {"allow": ["command(ws-gemini-local)"], "defaultMode": "plan"}}
        """, to: workspace.appendingPathComponent(".gemini/settings.local.json"))
        try writeJSON("""
        {"permissions": {"allow": ["command(ws-agents)"]}}
        """, to: workspace.appendingPathComponent(".agents/settings.json"))
        try writeJSON("""
        {"permissions": {"allow": ["command(ws-agents-local)"]}}
        """, to: workspace.appendingPathComponent(".agents/settings.local.json"))
        try writeJSON("""
        {"permissions": {"allow": ["command(ws-agent)"]}}
        """, to: workspace.appendingPathComponent(".agent/settings.json"))
        try writeJSON("""
        {"enableTerminalSandbox": true, "permissions": {"allow": ["command(ws-agent-local)"], "defaultMode": "bypass-permissions"}}
        """, to: workspace.appendingPathComponent(".agent/settings.local.json"))

        let merged = AgyPermissionSettings.loadMerged(
            globalURL: globalURL,
            sharedConfigURL: sharedURL,
            projectsDirectoryURL: projectsDir,
            workspacePaths: [workspace.path],
            cwd: workspaceSubdir.path
        )

        XCTAssertEqual(merged.permissionMode, .bypassPermissions)
        XCTAssertEqual(merged.terminalSandboxEnabled, true)
        for expected in [
            "command(pwd)",
            "command(ls)",
            "command(git status)",
            "command(swift build)",
            "command(swift test)",
            "command(git log)",
            "command(ws-gemini)",
            "command(ws-gemini-local)",
            "command(ws-agents)",
            "command(ws-agents-local)",
            "command(ws-agent)",
            "command(ws-agent-local)"
        ] {
            XCTAssertTrue(merged.allow.contains(expected), "Missing \(expected)")
        }
        XCTAssertFalse(merged.allow.contains("command(curl evil.com)"))
        XCTAssertFalse(merged.deny.contains("command(ls)"))
        XCTAssertFalse(merged.allow.contains("command(echo sibling-should-not-load)"))

        // Verify sibling settings.local.json is NOT loaded when globalURL filename != settings.json.
        let customGlobalURL = globalDir.appendingPathComponent("custom.json")
        try writeJSON("""
        {"permissions": {"defaultMode": "plan", "allow": ["command(only-custom)"]}}
        """, to: customGlobalURL)
        let customMerged = AgyPermissionSettings.loadMerged(
            globalURL: customGlobalURL,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: [],
            cwd: nil
        )
        XCTAssertEqual(customMerged.permissionMode, .plan)
        XCTAssertEqual(customMerged.allow, ["command(only-custom)"])
        XCTAssertNil(customMerged.terminalSandboxEnabled)

        // Verify project file matching does not trigger when root is only a string prefix of workspace.
        let prefixCheck = AgyPermissionSettings.loadMerged(
            globalURL: nil,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: [workspacePrefixSibling.path],
            cwd: nil
        )
        XCTAssertTrue(prefixCheck.allow.contains("command(swift build)")) // inside ws/
        XCTAssertTrue(prefixCheck.allow.contains("command(echo sibling-should-not-load)"))
        XCTAssertFalse(prefixCheck.allow.contains("command(swift test)")) // exact ws/my-repo only
    }

    func testLoadMergedSandboxLaterExplicitOverridesAndNilPreserves() throws {
        let root = try makeTempDirectory(prefix: "agy-sandbox-merge")
        defer { try? FileManager.default.removeItem(at: root) }

        let sharedURL = root.appendingPathComponent("shared.json")
        let globalURL = root.appendingPathComponent("global/settings.json")
        let localURL = root.appendingPathComponent("global/settings.local.json")
        let workspace = root.appendingPathComponent("repo", isDirectory: true)

        try writeJSON(#"{"enableTerminalSandbox": true}"#, to: sharedURL)
        try writeJSON(#"{"permissions": {"allow": ["command(ls)"]}}"#, to: globalURL)
        try writeJSON(#"{"terminalSandbox": false}"#, to: localURL)
        try writeJSON(#"{"permissions": {"allow": ["command(pwd)"]}}"#, to: workspace.appendingPathComponent(".gemini/settings.json"))

        let merged = AgyPermissionSettings.loadMerged(
            globalURL: globalURL,
            sharedConfigURL: sharedURL,
            projectsDirectoryURL: nil,
            workspacePaths: [workspace.path]
        )
        XCTAssertEqual(merged.terminalSandboxEnabled, false)
    }

    // MARK: - 4. Rule Action Aliases & Colon-Wildcard Syntax

    func testRuleActionAliases() {
        let settings = AgyPermissionSettings(
            allow: [
                "run_command(swift test)",
                "run_shell_command(swift build)",
                "execute_command(git status)",
                "bash(git diff)",
                "shell(git log)",
                "sh(pwd)",
                "zsh(whoami)",
                "view_file(/repo/src/*)",
                "list_dir(/repo/docs)",
                "grep_search(/repo/lib)",
                "find_by_name(/repo/tools)",
                "glob(/repo/scripts)",
                "grep(/repo/config)",
                "edit_file(/repo/out/*)",
                "write_to_file(/repo/gen/*)",
                "replace_file_content(/repo/a.txt)",
                "multi_replace_file_content(/repo/b.txt)",
                "apply_patch(/repo/c.txt)",
                "patch_file(/repo/d.txt)",
                "call_mcp_tool(github/*)",
                "fetch_url(docs.swift.org)",
                "web_fetch(developer.apple.com)",
                "browser(openai.com)",
                "open_url(anthropic.com)"
            ]
        )

        // Command aliases
        for cmd in ["swift test --parallel", "swift build", "git status -s", "git diff HEAD", "git log -n 1", "pwd", "whoami"] {
            XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: cmd), .allow, "cmd=\(cmd)")
        }

        // Read aliases
        for path in [
            "/repo/src/A.swift",
            "/repo/docs/README.md",
            "/repo/lib/core.swift",
            "/repo/tools/run.sh",
            "/repo/scripts/build.py",
            "/repo/config/app.json"
        ] {
            XCTAssertEqual(settings.evaluate(toolName: "read_file", commandPreview: path, targetPath: path), .allow, "path=\(path)")
        }

        // Write aliases
        for path in [
            "/repo/out/result.txt",
            "/repo/gen/model.swift",
            "/repo/a.txt",
            "/repo/b.txt",
            "/repo/c.txt",
            "/repo/d.txt"
        ] {
            XCTAssertEqual(settings.evaluate(toolName: "edit_file", commandPreview: path, targetPath: path), .allow, "path=\(path)")
        }

        // MCP alias
        XCTAssertEqual(
            settings.evaluate(toolName: "call_mcp_tool", commandPreview: "github/list_issues", mcpServer: "github", mcpTool: "list_issues"),
            .allow
        )

        // URL/Browser aliases
        for url in [
            "https://docs.swift.org/swift-book/",
            "https://developer.apple.com/documentation",
            "https://platform.openai.com/docs",
            "https://docs.anthropic.com/en/docs"
        ] {
            XCTAssertEqual(settings.evaluate(toolName: "read_url", commandPreview: url, targetURL: url), .allow, "url=\(url)")
        }
    }

    func testColonWildcardSyntax() {
        let settings = AgyPermissionSettings(
            allow: [
                "command(git status:*)",
                "bash(swift test:*)"
            ],
            deny: [
                "command(git push:*)"
            ]
        )

        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status --short"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status2"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "swift test --filter Core"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git push origin main"), .deny)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && git push"), .deny)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && ls"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status $FLAG"), .unspecified)

        // Empty prefix before :* must never match anything.
        let emptyPrefix = AgyPermissionSettings(allow: ["command(:*)"])
        XCTAssertEqual(emptyPrefix.evaluate(toolName: "run_command", commandPreview: "ls"), .unspecified)
    }

    // MARK: - 5. Quote-Aware Splitting & Dynamic Shell Constructs

    func testSplitCommandSegments() {
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git status && swift test || echo fail; ls | wc -l"),
            ["git status", "swift test", "echo fail", "ls", "wc -l"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("echo first\necho second\n"),
            ["echo first", "echo second"]
        )
        // Quotes and escapes protect delimiters.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("echo 'a && b; c | d' && echo \"e || f; \\\"g\\\"\""),
            ["echo 'a && b; c | d'", "echo \"e || f; \\\"g\\\"\""]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments(#"echo a\;b && echo c\|d && echo e\ f"#),
            [#"echo a\;b"#, #"echo c\|d"#, #"echo e\ f"#]
        )
        // Redirections are NOT split, standalone background & IS split.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git status 2>&1 && cmd <&3 & echo bg"),
            ["git status 2>&1", "cmd <&3", "echo bg"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("cmd &>/dev/null && cmd2 &>>out.log"),
            ["cmd &>/dev/null", "cmd2 &>>out.log"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("cmd1 >&2"),
            ["cmd1 >&2"]
        )
        // Quoted '>' must not shield a following standalone '&'.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments(#"echo "x>"&whoami"#),
            [#"echo "x>""#, "whoami"]
        )
        // Trailing background & drops empty trailing segment.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("sleep 1 &"),
            ["sleep 1"]
        )
        // CRLF command separator splits segments properly in Swift grapheme handling.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git status\r\ncurl evil.com"),
            ["git status", "curl evil.com"]
        )
        // POSIX clobber redirection >| must not split, while quoted '>' still splits before '|'.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("echo hi >| out.txt"),
            ["echo hi >| out.txt"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments(#"echo "x>"|cat"#),
            [#"echo "x>""#, "cat"]
        )
        // ANSI-C quoting $'...' keeps escaped quotes and embedded delimiters intact.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("echo $'a\\'' && curl evil.com"),
            ["echo $'a\\''", "curl evil.com"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("echo $'a\\\\' && curl evil.com"),
            ["echo $'a\\\\'", "curl evil.com"]
        )
        // Unquoted backslash-newline (LF and CRLF) continuations do not split,
        // while an escaped double backslash before newline DOES split.
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git \\\npush origin main"),
            ["git \\\npush origin main"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git \\\r\npush origin main"),
            ["git \\\r\npush origin main"]
        )
        XCTAssertEqual(
            AgyPermissionSettings.splitCommandSegments("git status \\\\\ncurl evil.com"),
            ["git status \\\\", "curl evil.com"]
        )
        XCTAssertEqual(AgyPermissionSettings.splitCommandSegments("   ; && \n  "), [])
    }

    func testHasDynamicShellConstruct() {
        // Dynamic constructs (unquoted and double-quoted).
        let dynamicCases = [
            "echo $(id)",
            #"echo "$(whoami)""#,
            "echo `id`",
            #"echo "`id`""#,
            "echo $HOME",
            #"echo "$HOME""#,
            "echo ${HOME}",
            #"echo "${PATH}""#,
            "echo $_var",
            "echo $?",
            "echo $*",
            "echo $@",
            "echo $#",
            "echo $!",
            "echo $$",
            "echo $1",
            "echo $100",
            "diff <(ls a) <(ls b)",
            "tee >(wc -l)",
            "echo {a,b}",
            "echo {a,}",
            "echo {a,{b,c}}",
            #"echo '\'$HOME"#,
            #"echo 'a\'$HOME"#,
            #"echo "\\$HOME""#,
            "echo $'a\\''",
            "echo $'a\\'' && curl evil.com",
            #"echo \\$'a'"#,
            "echo {1..5}",
            "echo {a..z..2}",
            "echo $-",
            #"echo "$-""#
        ]
        for seg in dynamicCases {
            XCTAssertTrue(AgyPermissionSettings.hasDynamicShellConstruct(seg), "Expected dynamic: \(seg)")
        }

        // Literal / safe constructs.
        let safeCases = [
            "git status --short",
            "echo '$HOME'",
            "echo '$(id)'",
            "echo '`id`'",
            "echo '{a,b}'",
            "echo '<(ls)'",
            "echo '>(cat)'",
            #"echo "<(ls)""#,
            #"echo "{a,b}""#,
            #"echo "\$HOME""#,
            #"echo "\`id\`""#,
            #"echo "\$(id)""#,
            #"echo \$HOME"#,
            #"echo \`id\`"#,
            #"echo \{a,b\}"#,
            "echo {single}",
            "echo {a,b",
            #"echo {a','b}"#,
            #"echo {a\,b}"#,
            "echo $",
            "echo $ foo",
            "echo '$'",
            #"echo '$'\''"#,
            #"echo "$'a'""#,
            #"echo \$'a'"#,
            "echo {a.b}",
            "echo '{1..5}'",
            #"echo "{1..5}""#,
            "echo '$-'",
            #"echo \$-"#
        ]
        for seg in safeCases {
            XCTAssertFalse(AgyPermissionSettings.hasDynamicShellConstruct(seg), "Expected safe: \(seg)")
        }
    }

    func testCommandEvaluationCompoundSafetyDynamicProtectionAndPrecedence() {
        let settings = AgyPermissionSettings(
            allow: [
                "command(git status)",
                "command(swift test)",
                "command(echo)",
                "command(git log && git branch)",
                "command(printf $LITERAL)"
            ],
            ask: [
                "command(git push)"
            ],
            deny: [
                "command(rm -rf)"
            ]
        )

        // Single safe segment allowed.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status --short"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo 'literal $HOME'"), .allow)

        // Redirection stays in single segment and is allowed.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status 2>&1"), .allow)

        // Dynamic constructs block plain prefix allow rules.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo $HOME"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: #"echo "$HOME""#), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo $(whoami)"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo `whoami`"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo {a,b}"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "echo <(ls)"), .unspecified)

        // Exact normalized match still matches even with dynamic construct.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "printf $LITERAL"), .allow)

        // Explicit glob / regex / wildcard allow still matches dynamic constructs.
        let globSettings = AgyPermissionSettings(allow: ["command(echo *)"])
        XCTAssertEqual(globSettings.evaluate(toolName: "run_command", commandPreview: "echo $HOME"), .allow)
        let regexSettings = AgyPermissionSettings(allow: ["command(regex:^echo\\s+)"])
        XCTAssertEqual(regexSettings.evaluate(toolName: "run_command", commandPreview: "echo $(id)"), .allow)
        let wildcardSettings = AgyPermissionSettings(allow: ["command(*)"])
        XCTAssertEqual(wildcardSettings.evaluate(toolName: "run_command", commandPreview: "echo $HOME && ls"), .allow)
        XCTAssertEqual(wildcardSettings.evaluate(toolName: "run_command", commandPreview: ""), .allow)

        // Multi-segment: ALL allowed -> allow; partial allowed -> unspecified; exact full command -> allow.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && swift test"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && curl evil.com"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status & curl evil.com"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && echo $HOME"), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git log && git branch"), .allow)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git log && git branch && ls"), .unspecified)

        // Deny > Ask > Allow even with compound commands and dynamic constructs.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && git push origin main"), .ask)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git status && rm -rf /tmp/x"), .deny)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "rm -rf $DIR"), .deny)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git push $REMOTE"), .ask)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "git push && rm -rf /tmp/x"), .deny)

        // Empty or separator-only commands do not match prefix rules.
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: ""), .unspecified)
        XCTAssertEqual(settings.evaluate(toolName: "run_command", commandPreview: "   ; && "), .unspecified)
    }

    func testMultiSegmentFullCommandShortcutRejectsGlobAndRegexBypass() {
        let globSettings = AgyPermissionSettings(allow: ["command(git *)"])
        let colonSettings = AgyPermissionSettings(allow: ["command(git:*)"])
        let regexSettings = AgyPermissionSettings(allow: ["command(regex:^git\\s+)"])
        let exactCompoundSettings = AgyPermissionSettings(allow: ["command(git status && swift test)"])
        let wildcardSettings = AgyPermissionSettings(allow: ["command(*)"])

        let bypassCommands = [
            "git status && curl evil.com",
            "git status; unknown-cmd",
            "git status | sh",
            "git status\ncurl evil.com",
            "git status\r\ncurl evil.com"
        ]
        for ruleSet in [globSettings, colonSettings, regexSettings] {
            for cmd in bypassCommands {
                XCTAssertEqual(ruleSet.evaluate(toolName: "run_command", commandPreview: cmd), .unspecified, "cmd=\(cmd)")
            }
            // All segments matching the rule still allow.
            XCTAssertEqual(ruleSet.evaluate(toolName: "run_command", commandPreview: "git status && git diff"), .allow)
        }

        XCTAssertEqual(
            exactCompoundSettings.evaluate(toolName: "run_command", commandPreview: "git status && swift test"),
            .allow
        )
        XCTAssertEqual(
            exactCompoundSettings.evaluate(toolName: "run_command", commandPreview: "git status && swift test && ls"),
            .unspecified
        )
        XCTAssertEqual(
            wildcardSettings.evaluate(toolName: "run_command", commandPreview: "git status && curl evil.com"),
            .allow
        )
    }

    func testAnsiCQuotingPreventsQuoteDesyncAndBlocksPrefixAllow() {
        let allowEchoDenyCurl = AgyPermissionSettings(
            allow: ["command(echo)"],
            deny: ["command(curl)"]
        )
        XCTAssertEqual(
            allowEchoDenyCurl.evaluate(toolName: "run_command", commandPreview: "echo $'a\\'' && curl evil.com"),
            .deny
        )

        let allowEchoOnly = AgyPermissionSettings(allow: ["command(echo)"])
        XCTAssertEqual(
            allowEchoOnly.evaluate(toolName: "run_command", commandPreview: "echo $'a\\'' && curl evil.com"),
            .unspecified
        )
        XCTAssertEqual(
            allowEchoOnly.evaluate(toolName: "run_command", commandPreview: "echo $'a\\''"),
            .unspecified
        )

        let allowExactAnsiC = AgyPermissionSettings(allow: ["command(echo $'a\\'')"])
        XCTAssertEqual(
            allowExactAnsiC.evaluate(toolName: "run_command", commandPreview: "echo $'a\\''"),
            .allow
        )
    }

    func testBackslashNewlineLineContinuationNormalization() {
        let allowGitDenyPush = AgyPermissionSettings(
            allow: ["command(git)"],
            deny: ["command(git push)"]
        )
        XCTAssertEqual(
            allowGitDenyPush.evaluate(toolName: "run_command", commandPreview: "git \\\npush origin main"),
            .deny
        )
        XCTAssertEqual(
            allowGitDenyPush.evaluate(toolName: "run_command", commandPreview: "git \\\r\npush origin main"),
            .deny
        )

        let allowRmAskRmRf = AgyPermissionSettings(
            allow: ["command(rm)"],
            ask: ["command(rm -rf)"]
        )
        XCTAssertEqual(
            allowRmAskRmRf.evaluate(toolName: "run_command", commandPreview: "rm \\\n-rf /tmp/x"),
            .ask
        )

        let allowGitPush = AgyPermissionSettings(allow: ["command(git push)"])
        XCTAssertEqual(
            allowGitPush.evaluate(toolName: "run_command", commandPreview: "git \\\npush origin main"),
            .allow
        )

        // Double-quoted line continuations are removed; single-quoted and ANSI-C literal sequences are preserved.
        let allowDoubleQuoted = AgyPermissionSettings(allow: ["command(echo \"ab\")"])
        XCTAssertEqual(
            allowDoubleQuoted.evaluate(toolName: "run_command", commandPreview: "echo \"a\\\nb\""),
            .allow
        )
        XCTAssertEqual(
            allowDoubleQuoted.evaluate(toolName: "run_command", commandPreview: "echo \"a\\\r\nb\""),
            .allow
        )
        let allowSingleQuoted = AgyPermissionSettings(allow: ["command(echo 'ab')"])
        XCTAssertEqual(
            allowSingleQuoted.evaluate(toolName: "run_command", commandPreview: "echo 'a\\\nb'"),
            .unspecified
        )
        let allowSingleQuotedLiteral = AgyPermissionSettings(allow: ["command(echo 'a\\\nb')"])
        XCTAssertEqual(
            allowSingleQuotedLiteral.evaluate(toolName: "run_command", commandPreview: "echo 'a\\\nb'"),
            .allow
        )
        let allowAnsiCQuoted = AgyPermissionSettings(allow: ["command(echo $'ab')"])
        XCTAssertEqual(
            allowAnsiCQuoted.evaluate(toolName: "run_command", commandPreview: "echo $'a\\\nb'"),
            .unspecified
        )
        let allowAnsiCQuotedLiteral = AgyPermissionSettings(allow: ["command(echo $'a\\\nb')"])
        XCTAssertEqual(
            allowAnsiCQuotedLiteral.evaluate(toolName: "run_command", commandPreview: "echo $'a\\\nb'"),
            .allow
        )

        // Escaped double backslash before newline splits into two segments.
        let allowGitOnly = AgyPermissionSettings(allow: ["command(git)"])
        XCTAssertEqual(
            allowGitOnly.evaluate(toolName: "run_command", commandPreview: "git status \\\\\ncurl evil.com"),
            .unspecified
        )
    }

    func testGlobPathRulesNormalizeSymlinksAndTraversalForAllowAndDeny() throws {
        let root = try makeTempDirectory(prefix: "agy-glob-path")
        defer { try? FileManager.default.removeItem(at: root) }

        let realDir = root.appendingPathComponent("real", isDirectory: true)
        let otherDir = root.appendingPathComponent("other", isDirectory: true)
        let linkDir = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let fileInReal = realDir.appendingPathComponent("main.swift").path
        let fileInLink = linkDir.appendingPathComponent("main.swift").path

        // /tmp -> /private/tmp symlink normalization for allow and deny glob rules.
        let tmpAllow = AgyPermissionSettings(allow: ["read_file(/tmp/agy-glob-demo/*.swift)"])
        XCTAssertEqual(
            tmpAllow.evaluate(toolName: "read_file", commandPreview: "/private/tmp/agy-glob-demo/App.swift", targetPath: "/private/tmp/agy-glob-demo/App.swift"),
            .allow
        )
        let tmpDeny = AgyPermissionSettings(
            allow: ["read_file(*)"],
            deny: ["read_file(/tmp/agy-glob-demo/*.swift)"]
        )
        XCTAssertEqual(
            tmpDeny.evaluate(toolName: "read_file", commandPreview: "/private/tmp/agy-glob-demo/Secret.swift", targetPath: "/private/tmp/agy-glob-demo/Secret.swift"),
            .deny
        )

        // /etc -> /private/etc symlink normalization for allow and deny glob rules.
        let etcAllow = AgyPermissionSettings(allow: ["read_file(/etc/*.conf)"])
        XCTAssertEqual(
            etcAllow.evaluate(toolName: "read_file", commandPreview: "/private/etc/test.conf", targetPath: "/private/etc/test.conf"),
            .allow
        )
        let etcDeny = AgyPermissionSettings(
            allow: ["read_file(*)"],
            deny: ["write_file(/etc/*.conf)"]
        )
        XCTAssertEqual(
            etcDeny.evaluate(toolName: "write_file", commandPreview: "/private/etc/test.conf", targetPath: "/private/etc/test.conf"),
            .deny
        )

        // Directory symlink + '..' traversal normalization for allow and deny glob rules.
        let traversalAllow = AgyPermissionSettings(allow: ["read_file(\(otherDir.path)/../link/*.swift)"])
        XCTAssertEqual(
            traversalAllow.evaluate(toolName: "read_file", commandPreview: fileInReal, targetPath: fileInReal),
            .allow
        )
        let traversalDeny = AgyPermissionSettings(
            allow: ["read_file(*)"],
            deny: ["read_file(\(otherDir.path)/../link/*.swift)"]
        )
        XCTAssertEqual(
            traversalDeny.evaluate(toolName: "read_file", commandPreview: fileInReal, targetPath: fileInReal),
            .deny
        )
        XCTAssertEqual(
            traversalDeny.evaluate(toolName: "read_file", commandPreview: fileInLink, targetPath: fileInLink),
            .deny
        )
    }

    func testProjectJSONIgnoresRelativeAndRootPathsForNonRootWorkspace() throws {
        let root = try makeTempDirectory(prefix: "agy-proj-guard")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectsDir = root.appendingPathComponent("projects", isDirectory: true)
        try writeJSON("""
        {"path": "/", "allow": ["command(echo root-should-not-merge)"]}
        """, to: projectsDir.appendingPathComponent("01-root.json"))
        try writeJSON("""
        {"path": ".", "allow": ["command(echo dot-should-not-merge)"]}
        """, to: projectsDir.appendingPathComponent("02-dot.json"))
        try writeJSON("""
        {"path": "relative/dir", "allow": ["command(echo rel-should-not-merge)"]}
        """, to: projectsDir.appendingPathComponent("03-rel.json"))

        let merged = AgyPermissionSettings.loadMerged(
            globalURL: nil,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: ["/workspace/app"],
            cwd: nil
        )
        XCTAssertFalse(merged.allow.contains("command(echo root-should-not-merge)"))
        XCTAssertFalse(merged.allow.contains("command(echo dot-should-not-merge)"))
        XCTAssertFalse(merged.allow.contains("command(echo rel-should-not-merge)"))

        // Bare '/' project JSON matches only when the workspace root itself is '/'.
        let rootMerged = AgyPermissionSettings.loadMerged(
            globalURL: nil,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: ["/"],
            cwd: nil
        )
        XCTAssertTrue(rootMerged.allow.contains("command(echo root-should-not-merge)"))
        XCTAssertFalse(rootMerged.allow.contains("command(echo dot-should-not-merge)"))
    }

    // MARK: - 6. toolPermission & unsandboxed(...) Rules

    func testToolPermissionKeyParsingAcrossScopes() {
        XCTAssertEqual(
            AgyPermissionSettings.parse(data: Data(#"{"toolPermission": "always-proceed"}"#.utf8)).permissionMode,
            .bypassPermissions
        )
        XCTAssertEqual(
            AgyPermissionSettings.parse(data: Data(#"{"toolPermission": "proceed-in-sandbox"}"#.utf8)).permissionMode,
            .proceedInSandbox
        )
        XCTAssertEqual(
            AgyPermissionSettings.parse(data: Data(#"{"toolPermission": "request-review"}"#.utf8)).permissionMode,
            .defaultMode
        )

        XCTAssertEqual(
            AgyPermissionSettings.parse(
                data: Data(#"{"userSettings": {"toolPermission": "proceed-in-sandbox"}}"#.utf8)
            ).permissionMode,
            .proceedInSandbox
        )
        XCTAssertEqual(
            AgyPermissionSettings.parse(
                data: Data(#"{"userSettings": {"permissions": {"toolPermission": "always-proceed"}}}"#.utf8)
            ).permissionMode,
            .bypassPermissions
        )
        XCTAssertEqual(
            AgyPermissionSettings.parse(
                data: Data(#"{"permissions": {"toolPermission": "proceed_in_sandbox"}}"#.utf8)
            ).permissionMode,
            .proceedInSandbox
        )

        // Specificity: permissions > userSettings.permissions > userSettings > top-level.
        let layered = AgyPermissionSettings.parse(data: Data("""
        {
          "toolPermission": "request-review",
          "userSettings": {
            "toolPermission": "always-proceed",
            "permissions": {
              "toolPermission": "proceed-in-sandbox"
            }
          }
        }
        """.utf8))
        XCTAssertEqual(layered.permissionMode, .proceedInSandbox)

        let topPermsOverride = AgyPermissionSettings.parse(data: Data("""
        {
          "toolPermission": "always-proceed",
          "permissions": {
            "defaultMode": "request-review"
          }
        }
        """.utf8))
        XCTAssertEqual(topPermsOverride.permissionMode, .defaultMode)
    }

    func testPermissionGrantsParsingFlatNestedAndProjectJSON() throws {
        // Direct flat array, flat dict, nested permissionGrants dict, nested array, and userSettings.permissionGrants.
        let flatArray = AgyPermissionSettings.parse(data: Data(#"{"permissionGrants": ["command(swift build)"]}"#.utf8))
        XCTAssertEqual(flatArray.allow, ["command(swift build)"])

        let flatDict = AgyPermissionSettings.parse(data: Data("""
        {
          "permissionGrants": {
            "allow": ["command(git status)"],
            "ask": ["command(git push)"],
            "deny": ["command(sudo)"]
          }
        }
        """.utf8))
        XCTAssertEqual(flatDict.allow, ["command(git status)"])
        XCTAssertEqual(flatDict.ask, ["command(git push)"])
        XCTAssertEqual(flatDict.deny, ["command(sudo)"])

        let nestedDict = AgyPermissionSettings.parse(data: Data("""
        {
          "permissionGrants": {
            "permissionGrants": {
              "allow": ["unsandboxed(git push)"],
              "ask": ["unsandboxed(*)"],
              "deny": ["command(rm -rf)"]
            }
          },
          "userSettings": {
            "permissionGrants": {
              "permissionGrants": ["command(ls)"]
            }
          }
        }
        """.utf8))
        XCTAssertEqual(nestedDict.allow, ["unsandboxed(git push)", "command(ls)"])
        XCTAssertEqual(nestedDict.ask, ["unsandboxed(*)"])
        XCTAssertEqual(nestedDict.deny, ["command(rm -rf)"])

        // Project JSON files loaded via loadMerged support both flat and nested permissionGrants.
        let root = try makeTempDirectory(prefix: "agy-proj-grants")
        defer { try? FileManager.default.removeItem(at: root) }

        let projectsDir = root.appendingPathComponent("projects", isDirectory: true)
        let workspace = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        try writeJSON("""
        {
          "workspacePath": "\(workspace.path)",
          "permissionGrants": {
            "allow": ["command(swift test)"],
            "ask": ["command(gh pr create)"]
          }
        }
        """, to: projectsDir.appendingPathComponent("01-flat.json"))

        try writeJSON("""
        {
          "workspacePath": "\(workspace.path)",
          "permissionGrants": {
            "permissionGrants": {
              "allow": ["unsandboxed(git push)"],
              "deny": ["unsandboxed(rm -rf)"]
            }
          }
        }
        """, to: projectsDir.appendingPathComponent("02-nested.json"))

        let merged = AgyPermissionSettings.loadMerged(
            globalURL: nil,
            sharedConfigURL: nil,
            projectsDirectoryURL: projectsDir,
            workspacePaths: [workspace.path]
        )
        XCTAssertTrue(merged.allow.contains("command(swift test)"))
        XCTAssertTrue(merged.allow.contains("unsandboxed(git push)"))
        XCTAssertTrue(merged.ask.contains("command(gh pr create)"))
        XCTAssertTrue(merged.deny.contains("unsandboxed(rm -rf)"))
    }

    func testUnsandboxedRuleActionMatchingAndSafety() {
        // allow: unsandboxed(git push) matches BOTH bypassSandbox == true and false, only for command tools.
        let allowPush = AgyPermissionSettings(allow: ["unsandboxed(git push)"])
        XCTAssertEqual(
            allowPush.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: true),
            .allow
        )
        XCTAssertEqual(
            allowPush.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: false),
            .allow
        )
        XCTAssertEqual(
            allowPush.evaluate(toolName: "run_command", commandPreview: "git push origin main"),
            .allow
        )
        XCTAssertEqual(
            allowPush.evaluate(toolName: "edit_file", commandPreview: "git push origin main", bypassSandbox: true),
            .unspecified
        )

        // allow: unsandboxed(*) and regex variant match both unsandboxed and sandboxed commands.
        let allowAny = AgyPermissionSettings(allow: ["unsandboxed(*)"])
        XCTAssertEqual(
            allowAny.evaluate(toolName: "run_command", commandPreview: "curl https://example.com", bypassSandbox: true),
            .allow
        )
        XCTAssertEqual(
            allowAny.evaluate(toolName: "run_command", commandPreview: "curl https://example.com", bypassSandbox: false),
            .allow
        )
        XCTAssertEqual(
            allowAny.evaluate(toolName: "run_command", commandPreview: "", bypassSandbox: true),
            .allow
        )

        let allowRegex = AgyPermissionSettings(allow: ["unsandboxed(regex:^git\\s+push)"])
        XCTAssertEqual(
            allowRegex.evaluate(toolName: "run_command", commandPreview: "git push --tags", bypassSandbox: true),
            .allow
        )
        XCTAssertEqual(
            allowRegex.evaluate(toolName: "run_command", commandPreview: "git push --tags", bypassSandbox: false),
            .allow
        )

        // ask: unsandboxed(*) overrides command/unsandboxed allow ONLY when bypassSandbox == true.
        let askUnsandboxed = AgyPermissionSettings(
            allow: ["command(git)", "unsandboxed(git push)"],
            ask: ["unsandboxed(*)"]
        )
        XCTAssertEqual(
            askUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git status", bypassSandbox: true),
            .ask
        )
        XCTAssertEqual(
            askUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git status", bypassSandbox: false),
            .allow
        )
        XCTAssertEqual(
            askUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: true),
            .ask
        )
        XCTAssertEqual(
            askUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: false),
            .allow
        )

        let askRegex = AgyPermissionSettings(ask: ["unsandboxed(regex:^git\\s+push)"])
        XCTAssertEqual(
            askRegex.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: true),
            .ask
        )
        XCTAssertEqual(
            askRegex.evaluate(toolName: "run_command", commandPreview: "git push origin main", bypassSandbox: false),
            .unspecified
        )

        // deny: unsandboxed(rm -rf) overrides allow ONLY when bypassSandbox == true.
        let denyRmRf = AgyPermissionSettings(
            allow: ["unsandboxed(*)", "command(*)"],
            deny: ["unsandboxed(rm -rf)"]
        )
        XCTAssertEqual(
            denyRmRf.evaluate(toolName: "run_command", commandPreview: "rm -rf /tmp/x", bypassSandbox: true),
            .deny
        )
        XCTAssertEqual(
            denyRmRf.evaluate(toolName: "run_command", commandPreview: "rm -rf /tmp/x", bypassSandbox: false),
            .allow
        )

        let denyAllUnsandboxed = AgyPermissionSettings(
            allow: ["command(git status)"],
            deny: ["unsandboxed(*)"]
        )
        XCTAssertEqual(
            denyAllUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git status", bypassSandbox: true),
            .deny
        )
        XCTAssertEqual(
            denyAllUnsandboxed.evaluate(toolName: "run_command", commandPreview: "git status", bypassSandbox: false),
            .allow
        )

        let denyRegex = AgyPermissionSettings(deny: ["unsandboxed(regex:rm\\s+-rf)"])
        XCTAssertEqual(
            denyRegex.evaluate(toolName: "run_command", commandPreview: "rm -rf /tmp/x", bypassSandbox: true),
            .deny
        )
        XCTAssertEqual(
            denyRegex.evaluate(toolName: "run_command", commandPreview: "rm -rf /tmp/x", bypassSandbox: false),
            .unspecified
        )

        // Mixed compound command: command(git status) + unsandboxed(git push) allows both bypass and sandboxed.
        let mixedAllow = AgyPermissionSettings(allow: ["command(git status)", "unsandboxed(git push)"])
        XCTAssertEqual(
            mixedAllow.evaluate(toolName: "run_command", commandPreview: "git status && git push", bypassSandbox: true),
            .allow
        )
        XCTAssertEqual(
            mixedAllow.evaluate(toolName: "run_command", commandPreview: "git status && git push", bypassSandbox: false),
            .allow
        )

        // Exact full compound command shortcut with unsandboxed(...) allows both bypass and sandboxed.
        let exactCompound = AgyPermissionSettings(allow: ["unsandboxed(git status && git push)"])
        XCTAssertEqual(
            exactCompound.evaluate(toolName: "run_command", commandPreview: "git status && git push", bypassSandbox: true),
            .allow
        )
        XCTAssertEqual(
            exactCompound.evaluate(toolName: "run_command", commandPreview: "git status && git push", bypassSandbox: false),
            .allow
        )

        // Deny > Ask > Allow on mixed compound commands.
        let mixedWithAsk = AgyPermissionSettings(
            allow: ["command(git status)", "unsandboxed(git push)"],
            ask: ["unsandboxed(git push)"]
        )
        XCTAssertEqual(
            mixedWithAsk.evaluate(toolName: "run_command", commandPreview: "git status && git push", bypassSandbox: true),
            .ask
        )
        let mixedWithDeny = AgyPermissionSettings(
            allow: ["command(git status)", "unsandboxed(rm -rf)"],
            deny: ["unsandboxed(rm -rf)"]
        )
        XCTAssertEqual(
            mixedWithDeny.evaluate(toolName: "run_command", commandPreview: "git status && rm -rf /tmp/x", bypassSandbox: true),
            .deny
        )

        // Dynamic shell construct disables prefix allow for unsandboxed(...) while explicit regex still matches.
        XCTAssertEqual(
            allowPush.evaluate(toolName: "run_command", commandPreview: "git push $(whoami)", bypassSandbox: true),
            .unspecified
        )
        XCTAssertEqual(
            allowRegex.evaluate(toolName: "run_command", commandPreview: "git push $(whoami)", bypassSandbox: true),
            .allow
        )
    }
}
