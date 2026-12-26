import Foundation
import IslandCore
import XCTest
@testable import IslandIPC

final class PushNoticeCLIParserTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_735_100_000)

    func testMinimalArgumentsApplyExpectedDefaults() throws {
        let request = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Deploy Ready", "--body", "Staging build finished."],
            defaultSocketPath: "/tmp/default.sock",
            now: fixedDate
        )

        XCTAssertEqual(request.socketPath, "/tmp/default.sock")
        XCTAssertFalse(request.notice.id.isEmpty)
        XCTAssertNotNil(UUID(uuidString: request.notice.id))
        XCTAssertEqual(request.notice.source, "external-cli")
        XCTAssertEqual(request.notice.title, "Deploy Ready")
        XCTAssertEqual(request.notice.body, "Staging build finished.")
        XCTAssertNil(request.notice.badgeText)
        XCTAssertEqual(request.notice.company, .custom("提醒"))
        XCTAssertEqual(request.notice.priority, .high)
        XCTAssertEqual(request.notice.style, .info)
        XCTAssertTrue(request.notice.autoExpand)
        XCTAssertFalse(request.notice.persistUntilDismissed)
        XCTAssertEqual(request.notice.createdAt, fixedDate)
        XCTAssertNil(request.notice.actionLabel)
        XCTAssertNil(request.notice.actionPayload)
    }

    func testAllFlagsAndEqualsSyntax() throws {
        let request = try PushNoticeCLIParser.parse(
            arguments: [
                "--id=notice-42",
                "--source", "ci-bot",
                "--title=Build Failed",
                "--body", "Pipeline #128 failed on macOS=15.",
                "--badge=CI",
                "--company=anthropic",
                "--priority", "urgent",
                "--style=error",
                "--no-auto-expand",
                "--persist",
                "--action-label=Open Logs",
                "--action-payload=https://example.com/runs?id=128",
                "--socket=/tmp/custom-island.sock"
            ],
            defaultSocketPath: "/tmp/default.sock",
            now: fixedDate
        )

        XCTAssertEqual(request.socketPath, "/tmp/custom-island.sock")
        XCTAssertEqual(
            request.notice,
            ExtensionNotice(
                id: "notice-42",
                source: "ci-bot",
                title: "Build Failed",
                body: "Pipeline #128 failed on macOS=15.",
                badgeText: "CI",
                company: .anthropic,
                priority: .urgent,
                style: .error,
                autoExpand: false,
                persistUntilDismissed: true,
                createdAt: fixedDate,
                actionLabel: "Open Logs",
                actionPayload: "https://example.com/runs?id=128"
            )
        )
    }

    func testCompanyMappingAndAutoExpandToggleOrder() throws {
        let cases: [(String, AICompany)] = [
            ("google", .google),
            ("OpenAI", .openai),
            ("ANTHROPIC", .anthropic),
            ("ollama", .ollama),
            ("Buildkite", .custom("Buildkite"))
        ]

        for (raw, expected) in cases {
            let request = try PushNoticeCLIParser.parse(
                arguments: ["--title", "T", "--body", "B", "--company", raw],
                now: fixedDate
            )
            XCTAssertEqual(request.notice.company, expected)
        }

        let reEnabled = try PushNoticeCLIParser.parse(
            arguments: ["--title", "T", "--body", "B", "--no-auto-expand", "--auto-expand"],
            now: fixedDate
        )
        XCTAssertTrue(reEnabled.notice.autoExpand)

        let disabledAgain = try PushNoticeCLIParser.parse(
            arguments: ["--title", "T", "--body", "B", "--auto-expand", "--no-auto-expand"],
            now: fixedDate
        )
        XCTAssertFalse(disabledAgain.notice.autoExpand)
    }

    func testReadsBodyFromStdinVariants() throws {
        let viaExplicitFlag = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Reminder", "--stdin"],
            stdinBody: "  line one\nline two  \n",
            now: fixedDate
        )
        XCTAssertEqual(viaExplicitFlag.notice.body, "line one\nline two")

        let viaDash = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Reminder", "--body", "-"],
            stdinBody: "  from dash stdin \n",
            now: fixedDate
        )
        XCTAssertEqual(viaDash.notice.body, "from dash stdin")

        let viaOmittedBody = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Reminder"],
            stdinBody: "  from implicit stdin\n",
            now: fixedDate
        )
        XCTAssertEqual(viaOmittedBody.notice.body, "from implicit stdin")

        let explicitBodyWinsWithoutStdinFlag = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Reminder", "--body", "direct body"],
            stdinBody: "ignored stdin",
            now: fixedDate
        )
        XCTAssertEqual(explicitBodyWinsWithoutStdinFlag.notice.body, "direct body")

        let explicitStdinOverridesBody = try PushNoticeCLIParser.parse(
            arguments: ["--title", "Reminder", "--body", "fallback", "--stdin"],
            stdinBody: "  piped body \n",
            now: fixedDate
        )
        XCTAssertEqual(explicitStdinOverridesBody.notice.body, "piped body")
    }

    func testShouldReadStdinBehavior() {
        XCTAssertFalse(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T", "--body", "B"],
                stdinIsTTY: true
            )
        )
        XCTAssertFalse(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T", "--body", "B"],
                stdinIsTTY: false
            )
        )
        XCTAssertFalse(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T"],
                stdinIsTTY: true
            )
        )
        XCTAssertTrue(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T"],
                stdinIsTTY: false
            )
        )
        XCTAssertTrue(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T", "--body", "-"],
                stdinIsTTY: true
            )
        )
        XCTAssertTrue(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "T", "--stdin"],
                stdinIsTTY: true
            )
        )
        XCTAssertFalse(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--title", "--stdin", "--body", "B"],
                stdinIsTTY: false
            )
        )
        XCTAssertFalse(
            PushNoticeCLIParser.shouldReadStdin(
                arguments: ["--unknown-flag"],
                stdinIsTTY: false
            )
        )
    }

    func testValidationErrors() {
        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--body", "hello"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingTitle)
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "   ", "--body", "hello"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingTitle)
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello"], stdinBody: "  \n ")
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingBody)
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body", "-"], stdinBody: nil)
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingBody)
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--stdin", "--body", "fallback"], stdinBody: "  ")
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingBody)
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body", "world", "--priority", "critical"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .invalidPriority("critical"))
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body", "world", "--style", "success"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .invalidStyle("success"))
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body", "world", "--bogus"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .unknownOption("--bogus"))
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body", "world", "--auto-expand=true"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .unknownOption("--auto-expand"))
        }

        XCTAssertThrowsError(
            try PushNoticeCLIParser.parse(arguments: ["--title", "hello", "--body"])
        ) { error in
            XCTAssertEqual(error as? PushNoticeCLIError, .missingValue("--body"))
        }
    }
}
