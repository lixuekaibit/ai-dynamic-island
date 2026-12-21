import Foundation

public enum TranslationDirection: String, CaseIterable, Hashable, Codable, Sendable {
    case auto
    case enToZh
    case zhToEn

    public var label: String {
        switch self {
        case .auto:
            return "自动中英"
        case .enToZh:
            return "英 → 中"
        case .zhToEn:
            return "中 → 英"
        }
    }

    public var next: TranslationDirection {
        switch self {
        case .auto:
            return .enToZh
        case .enToZh:
            return .zhToEn
        case .zhToEn:
            return .auto
        }
    }

    public var swapped: TranslationDirection {
        switch self {
        case .auto:
            return .auto
        case .enToZh:
            return .zhToEn
        case .zhToEn:
            return .enToZh
        }
    }
}

public struct TranslationResult: Equatable, Sendable {
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguage: String
    public let targetLanguage: String

    public init(
        sourceText: String,
        translatedText: String,
        sourceLanguage: String,
        targetLanguage: String
    ) {
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
    }

    public var resolvedDirectionLabel: String {
        let isSourceZh = sourceLanguage.lowercased().hasPrefix("zh")
        return isSourceZh ? "中 → 英" : "英 → 中"
    }
}

public enum GoogleTranslateEndpoint: CaseIterable, Equatable, Sendable {
    case googleAPIsDictChrome
    case clients5DictChrome

    public func buildURL(
        text: String,
        sourceLanguage: String,
        targetLanguage: String
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "https"

        switch self {
        case .googleAPIsDictChrome:
            components.host = "translate.googleapis.com"
            components.path = "/translate_a/single"
            components.queryItems = [
                URLQueryItem(name: "client", value: "dict-chrome-ex"),
                URLQueryItem(name: "sl", value: sourceLanguage),
                URLQueryItem(name: "tl", value: targetLanguage),
                URLQueryItem(name: "dt", value: "t"),
                URLQueryItem(name: "q", value: text)
            ]
        case .clients5DictChrome:
            components.host = "clients5.google.com"
            components.path = "/translate_a/t"
            components.queryItems = [
                URLQueryItem(name: "client", value: "dict-chrome-ex"),
                URLQueryItem(name: "sl", value: sourceLanguage),
                URLQueryItem(name: "tl", value: targetLanguage),
                URLQueryItem(name: "q", value: text)
            ]
        }

        return components.url
    }
}

public enum GoogleTranslateError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
    case emptyTranslation
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "翻译请求地址无效"
        case .invalidResponse:
            return "无法解析 Google 翻译返回结果"
        case .httpStatus(429):
            return "Google 翻译触发限流 (429)，请稍后重试或切换网络节点"
        case .httpStatus(let code):
            return "Google 翻译服务返回异常 (\(code))"
        case .emptyTranslation:
            return "未获取到有效译文"
        case .networkFailure(let message):
            return message
        }
    }
}

public struct GoogleTranslateService: Sendable {
    public typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let endpoints: [GoogleTranslateEndpoint]
    private let fetcher: DataFetcher

    public init(
        endpoints: [GoogleTranslateEndpoint] = GoogleTranslateEndpoint.allCases,
        fetcher: DataFetcher? = nil
    ) {
        self.endpoints = endpoints.isEmpty ? GoogleTranslateEndpoint.allCases : endpoints
        if let fetcher {
            self.fetcher = fetcher
        } else {
            self.fetcher = { request in
                try await URLSession.shared.data(for: request)
            }
        }
    }

    public static func containsChineseCharacters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2A6DF:
                return true
            default:
                continue
            }
        }
        return false
    }

    public static func resolveLanguagePair(
        for text: String,
        direction: TranslationDirection
    ) -> (source: String, target: String) {
        switch direction {
        case .enToZh:
            return ("en", "zh-CN")
        case .zhToEn:
            return ("zh-CN", "en")
        case .auto:
            if containsChineseCharacters(text) {
                return ("zh-CN", "en")
            }
            return ("en", "zh-CN")
        }
    }

    public static func buildRequestURL(
        text: String,
        sourceLanguage: String,
        targetLanguage: String,
        endpoint: GoogleTranslateEndpoint = .googleAPIsDictChrome
    ) -> URL? {
        endpoint.buildURL(
            text: text,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )
    }

    public static func parseResponseData(
        _ data: Data,
        sourceText: String,
        fallbackSourceLanguage: String,
        targetLanguage: String
    ) throws -> TranslationResult {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw GoogleTranslateError.invalidResponse
        }

        guard let rootArray = jsonObject as? [Any], !rootArray.isEmpty else {
            throw GoogleTranslateError.invalidResponse
        }

        // Format 1: clients5 explicit-sl string array, e.g. ["你好"]
        if let stringArray = rootArray as? [String] {
            let joined = stringArray.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                throw GoogleTranslateError.emptyTranslation
            }
            return TranslationResult(
                sourceText: sourceText,
                translatedText: joined,
                sourceLanguage: fallbackSourceLanguage,
                targetLanguage: targetLanguage
            )
        }

        // Format 2: translate_a/single nested segment array,
        // e.g. [[["你好","hello",null,null,10]], null, "en", ...]
        if let firstNested = rootArray.first as? [Any],
           let nestedSegments = firstNested as? [[Any]],
           nestedSegments.contains(where: { $0.first is String }) {
            let parts = nestedSegments.compactMap { $0.first as? String }
            let joined = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                throw GoogleTranslateError.emptyTranslation
            }
            let detectedSource: String
            if rootArray.count > 2, let detected = rootArray[2] as? String, !detected.isEmpty {
                detectedSource = detected
            } else {
                detectedSource = fallbackSourceLanguage
            }
            return TranslationResult(
                sourceText: sourceText,
                translatedText: joined,
                sourceLanguage: detectedSource,
                targetLanguage: targetLanguage
            )
        }

        // Format 3: clients5 auto-detect tuple array, e.g. [["你好世界", "en"]]
        if let tuples = rootArray as? [[Any]] {
            let parts = tuples.compactMap { $0.first as? String }
            let joined = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty else {
                throw GoogleTranslateError.emptyTranslation
            }
            let detectedSource: String
            if let firstTuple = tuples.first,
               firstTuple.count > 1,
               let detected = firstTuple[1] as? String,
               !detected.isEmpty {
                detectedSource = detected
            } else {
                detectedSource = fallbackSourceLanguage
            }
            return TranslationResult(
                sourceText: sourceText,
                translatedText: joined,
                sourceLanguage: detectedSource,
                targetLanguage: targetLanguage
            )
        }

        throw GoogleTranslateError.invalidResponse
    }

    public func translate(
        _ rawText: String,
        direction: TranslationDirection = .auto
    ) async throws -> TranslationResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GoogleTranslateError.emptyTranslation
        }

        let pair = Self.resolveLanguagePair(for: trimmed, direction: direction)
        var lastError: Error = GoogleTranslateError.invalidURL

        for endpoint in endpoints {
            try Task.checkCancellation()

            guard let url = endpoint.buildURL(
                text: trimmed,
                sourceLanguage: pair.source,
                targetLanguage: pair.target
            ) else {
                lastError = GoogleTranslateError.invalidURL
                continue
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 10
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await fetcher(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = GoogleTranslateError.networkFailure("网络连接失败，请检查网络或代理设置")
                continue
            }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                lastError = GoogleTranslateError.httpStatus(http.statusCode)
                continue
            }

            do {
                return try Self.parseResponseData(
                    data,
                    sourceText: trimmed,
                    fallbackSourceLanguage: pair.source,
                    targetLanguage: pair.target
                )
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError
    }
}
