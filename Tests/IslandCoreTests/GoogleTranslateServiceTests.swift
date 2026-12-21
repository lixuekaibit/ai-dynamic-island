import Foundation
import XCTest
@testable import IslandCore

final class GoogleTranslateServiceTests: XCTestCase {
    func testAutoLanguageDetectionBetweenEnglishAndChinese() {
        XCTAssertFalse(GoogleTranslateService.containsChineseCharacters("Hello dynamic island"))
        XCTAssertTrue(GoogleTranslateService.containsChineseCharacters("你好世界"))
        XCTAssertTrue(GoogleTranslateService.containsChineseCharacters("AI 灵动岛 v2"))

        let enPair = GoogleTranslateService.resolveLanguagePair(for: "Good morning", direction: .auto)
        XCTAssertEqual(enPair.source, "en")
        XCTAssertEqual(enPair.target, "zh-CN")

        let zhPair = GoogleTranslateService.resolveLanguagePair(for: "实时翻译测试", direction: .auto)
        XCTAssertEqual(zhPair.source, "zh-CN")
        XCTAssertEqual(zhPair.target, "en")

        let forcedEn = GoogleTranslateService.resolveLanguagePair(for: "中文", direction: .enToZh)
        XCTAssertEqual(forcedEn.source, "en")
        XCTAssertEqual(forcedEn.target, "zh-CN")

        let forcedZh = GoogleTranslateService.resolveLanguagePair(for: "Hello", direction: .zhToEn)
        XCTAssertEqual(forcedZh.source, "zh-CN")
        XCTAssertEqual(forcedZh.target, "en")
    }

    func testBuildRequestURLUsesDictChromeClientInsteadOfRateLimitedGTX() {
        let primaryURL = GoogleTranslateService.buildRequestURL(
            text: "Hello world",
            sourceLanguage: "en",
            targetLanguage: "zh-CN",
            endpoint: .googleAPIsDictChrome
        )
        XCTAssertNotNil(primaryURL)
        let primaryComponents = primaryURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(primaryComponents?.scheme, "https")
        XCTAssertEqual(primaryComponents?.host, "translate.googleapis.com")
        XCTAssertEqual(primaryComponents?.path, "/translate_a/single")
        let primaryQuery = Dictionary(
            uniqueKeysWithValues: (primaryComponents?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(primaryQuery["client"], "dict-chrome-ex")
        XCTAssertEqual(primaryQuery["sl"], "en")
        XCTAssertEqual(primaryQuery["tl"], "zh-CN")
        XCTAssertEqual(primaryQuery["dt"], "t")
        XCTAssertEqual(primaryQuery["q"], "Hello world")

        let fallbackURL = GoogleTranslateService.buildRequestURL(
            text: "Hello world",
            sourceLanguage: "en",
            targetLanguage: "zh-CN",
            endpoint: .clients5DictChrome
        )
        let fallbackComponents = fallbackURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(fallbackComponents?.host, "clients5.google.com")
        XCTAssertEqual(fallbackComponents?.path, "/translate_a/t")
        let fallbackQuery = Dictionary(
            uniqueKeysWithValues: (fallbackComponents?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(fallbackQuery["client"], "dict-chrome-ex")
    }

    func testParseAllGoogleTranslateResponseFormats() throws {
        // Format 1: translate_a/single multi-segment nested array
        let singleJSON = """
        [
          [
            ["你好，", "Hello, ", null, null, 10],
            ["世界！", "world!", null, null, 10]
          ],
          null,
          "en"
        ]
        """
        let singleResult = try GoogleTranslateService.parseResponseData(
            Data(singleJSON.utf8),
            sourceText: "Hello, world!",
            fallbackSourceLanguage: "en",
            targetLanguage: "zh-CN"
        )
        XCTAssertEqual(singleResult.translatedText, "你好，世界！")
        XCTAssertEqual(singleResult.sourceLanguage, "en")
        XCTAssertEqual(singleResult.targetLanguage, "zh-CN")
        XCTAssertEqual(singleResult.resolvedDirectionLabel, "英 → 中")

        // Format 2: clients5 explicit source-language string array
        let stringArrayJSON = #"["Hello. The weather is nice today."]"#
        let stringArrayResult = try GoogleTranslateService.parseResponseData(
            Data(stringArrayJSON.utf8),
            sourceText: "你好。今天天气不错。",
            fallbackSourceLanguage: "zh-CN",
            targetLanguage: "en"
        )
        XCTAssertEqual(stringArrayResult.translatedText, "Hello. The weather is nice today.")
        XCTAssertEqual(stringArrayResult.sourceLanguage, "zh-CN")
        XCTAssertEqual(stringArrayResult.resolvedDirectionLabel, "中 → 英")

        // Format 3: clients5 auto-detect tuple array
        let tupleArrayJSON = #"[["你好世界","en"]]"#
        let tupleArrayResult = try GoogleTranslateService.parseResponseData(
            Data(tupleArrayJSON.utf8),
            sourceText: "Hello world",
            fallbackSourceLanguage: "auto",
            targetLanguage: "zh-CN"
        )
        XCTAssertEqual(tupleArrayResult.translatedText, "你好世界")
        XCTAssertEqual(tupleArrayResult.sourceLanguage, "en")
        XCTAssertEqual(tupleArrayResult.resolvedDirectionLabel, "英 → 中")
    }

    func testParseHTMLRateLimitPageThrowsInvalidResponse() {
        let html = "<html><head><title>Sorry...</title></head><body>automated queries</body></html>"
        XCTAssertThrowsError(
            try GoogleTranslateService.parseResponseData(
                Data(html.utf8),
                sourceText: "hello",
                fallbackSourceLanguage: "en",
                targetLanguage: "zh-CN"
            )
        ) { error in
            XCTAssertEqual(error as? GoogleTranslateError, .invalidResponse)
        }
    }

    func testTranslateFallsBackToClients5WhenPrimaryReturnsHTTP429() async throws {
        actor RequestTracker {
            var hosts: [String] = []
            func record(_ host: String) { hosts.append(host) }
            func all() -> [String] { hosts }
        }

        let tracker = RequestTracker()
        let service = GoogleTranslateService { request in
            let url = try XCTUnwrap(request.url)
            let host = url.host ?? ""
            await tracker.record(host)

            if host == "translate.googleapis.com" {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: nil
                )!
                let html = "<html><title>Sorry...</title></html>"
                return (Data(html.utf8), response)
            }

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (Data(#"["你好"]"#.utf8), response)
        }

        let result = try await service.translate("hello", direction: .auto)
        XCTAssertEqual(result.translatedText, "你好")
        XCTAssertEqual(result.resolvedDirectionLabel, "英 → 中")

        let visitedHosts = await tracker.all()
        XCTAssertEqual(visitedHosts, ["translate.googleapis.com", "clients5.google.com"])
    }

    func testTranslateThrowsRateLimitErrorWhenAllEndpointsReturn429() async {
        let service = GoogleTranslateService { request in
            let url = request.url!
            let response = HTTPURLResponse(
                url: url,
                statusCode: 429,
                httpVersion: nil,
                headerFields: nil
            )!
            return (Data("<html>Sorry...</html>".utf8), response)
        }

        do {
            _ = try await service.translate("hello", direction: .enToZh)
            XCTFail("Expected HTTP 429 error when all endpoints are rate limited")
        } catch let error as GoogleTranslateError {
            XCTAssertEqual(error, .httpStatus(429))
            XCTAssertTrue(error.localizedDescription.contains("429"))
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testTranslateBidirectionalWithMockFetcher() async throws {
        let service = GoogleTranslateService { request in
            let url = try XCTUnwrap(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let tl = items.first(where: { $0.name == "tl" })?.value
            let payload: String
            if tl == "en" {
                payload = #"[[["Real-time translation","实时翻译",null,null,10]],null,"zh-CN"]"#
            } else {
                payload = #"[[["实时翻译","Real-time translation",null,null,10]],null,"en"]"#
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (Data(payload.utf8), response)
        }

        let zhToEn = try await service.translate("实时翻译", direction: .auto)
        XCTAssertEqual(zhToEn.translatedText, "Real-time translation")
        XCTAssertEqual(zhToEn.resolvedDirectionLabel, "中 → 英")

        let enToZh = try await service.translate("Real-time translation", direction: .auto)
        XCTAssertEqual(enToZh.translatedText, "实时翻译")
        XCTAssertEqual(enToZh.resolvedDirectionLabel, "英 → 中")
    }
}
