import AppKit
import Foundation
import IslandCore
import Observation
import SwiftUI

@MainActor
@Observable
final class TranslationViewModel {
    var sourceText: String = ""
    var translatedText: String = ""
    var direction: TranslationDirection = .auto
    var detectedDirectionLabel: String? = nil
    var isTranslating: Bool = false
    var errorMessage: String? = nil
    var didCopyResult: Bool = false

    private let service: GoogleTranslateService
    private var debounceTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?

    init(service: GoogleTranslateService = GoogleTranslateService()) {
        self.service = service
    }

    var effectiveDirectionBadge: String {
        if direction == .auto {
            if let detected = detectedDirectionLabel {
                return detected
            }
            let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return GoogleTranslateService.containsChineseCharacters(trimmed) ? "中 → 英" : "英 → 中"
            }
            return "英 ↔ 中"
        }
        return direction.label
    }

    var sourceLanguageHint: String {
        switch direction {
        case .enToZh:
            return "English"
        case .zhToEn:
            return "中文"
        case .auto:
            let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "自动识别"
            }
            return GoogleTranslateService.containsChineseCharacters(trimmed) ? "中文" : "English"
        }
    }

    var targetLanguageHint: String {
        switch direction {
        case .enToZh:
            return "中文"
        case .zhToEn:
            return "English"
        case .auto:
            let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Google 翻译"
            }
            return GoogleTranslateService.containsChineseCharacters(trimmed) ? "English" : "中文"
        }
    }

    func scheduleTranslation(immediate: Bool = false) {
        debounceTask?.cancel()
        debounceTask = nil

        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            translatedText = ""
            detectedDirectionLabel = nil
            errorMessage = nil
            isTranslating = false
            return
        }

        let currentDirection = direction
        let delay: Duration = immediate ? .zero : .milliseconds(350)

        debounceTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.performTranslation(text: trimmed, direction: currentDirection)
        }
    }

    func cycleDirection() {
        direction = direction.next
        scheduleTranslation(immediate: true)
    }

    func swapLanguagesAndText() {
        direction = direction.swapped
        let trimmedTarget = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTarget.isEmpty {
            sourceText = trimmedTarget
            translatedText = ""
            scheduleTranslation(immediate: true)
        } else {
            scheduleTranslation(immediate: true)
        }
    }

    func clear() {
        debounceTask?.cancel()
        debounceTask = nil
        sourceText = ""
        translatedText = ""
        detectedDirectionLabel = nil
        errorMessage = nil
        isTranslating = false
    }

    func copyTranslatedText() {
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)

        didCopyResult = true
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            self?.didCopyResult = false
        }
    }

    private func performTranslation(text: String, direction: TranslationDirection) async {
        isTranslating = true
        errorMessage = nil

        do {
            let result = try await service.translate(text, direction: direction)
            guard !Task.isCancelled else { return }
            translatedText = result.translatedText
            detectedDirectionLabel = result.resolvedDirectionLabel
            errorMessage = nil
            isTranslating = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            isTranslating = false
        }
    }
}

struct RealtimeTranslateView: View {
    @Bindable var viewModel: TranslationViewModel
    @FocusState private var isInputFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            controlBar

            HStack(spacing: 8) {
                sourceCard
                resultCard
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            DispatchQueue.main.async {
                isInputFocused = true
            }
        }
        .onChange(of: viewModel.sourceText) { _, _ in
            viewModel.scheduleTranslation(immediate: false)
        }
    }

    private var controlBar: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.cycleDirection()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(IslandPalette.skyAccent)
                    Text(viewModel.direction.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.textPrimary)
                    if viewModel.direction == .auto {
                        Text("· \(viewModel.effectiveDirectionBadge)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(IslandPalette.skyAccent)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
            }
            .buttonStyle(IslandPillButtonStyle())

            Button {
                viewModel.swapLanguagesAndText()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(IslandPalette.skyAccent)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(IslandPillButtonStyle())
            .help("互换中英方向与文本")

            Spacer(minLength: 4)

            if !viewModel.sourceText.isEmpty {
                Button {
                    viewModel.clear()
                    isInputFocused = true
                } label: {
                    Text("清空")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IslandPalette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(IslandPillButtonStyle(borderColor: IslandPalette.cardBorder.opacity(0.55)))
            }

            Button {
                viewModel.copyTranslatedText()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.didCopyResult ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(viewModel.didCopyResult ? "已复制" : "复制译文")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(
                    viewModel.translatedText.isEmpty
                        ? IslandPalette.textTertiary
                        : IslandPalette.textPrimary
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .buttonStyle(IslandPrimaryGlowButtonStyle(cornerRadius: 11, isCapsule: true))
            .disabled(viewModel.translatedText.isEmpty)
            .opacity(viewModel.translatedText.isEmpty ? 0.50 : 1.0)
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text("原文")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.skyAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(IslandPalette.badgeFillTop)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(IslandPalette.badgeBorder.opacity(0.65), lineWidth: 0.6)
                    )

                Text(viewModel.sourceLanguageHint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(IslandPalette.textSecondary)

                Spacer()

                if !viewModel.sourceText.isEmpty {
                    Text("\(viewModel.sourceText.count)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(IslandPalette.textTertiary)
                }
            }

            ScrollView {
                TextField(
                    "输入英文或中文，自动实时互译...",
                    text: $viewModel.sourceText,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(IslandPalette.textPrimary)
                .lineLimit(4...8)
                .focused($isInputFocused)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            OceanCardSurface(
                cornerRadius: 12,
                isHovered: isInputFocused,
                showBottomGlow: true
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            isInputFocused = true
        }
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text("译文")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.textPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(IslandPalette.secondaryCobaltGradient)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(IslandPalette.cobaltPillBorder.opacity(0.60), lineWidth: 0.6)
                    )

                Text(viewModel.targetLanguageHint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(IslandPalette.textSecondary)

                Spacer()

                if viewModel.isTranslating {
                    MiniWorkingPulseView(isAnimating: true)
                }
            }

            Group {
                if let error = viewModel.errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(error)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(IslandPalette.coralRed)
                            .lineLimit(3)

                        Button {
                            viewModel.scheduleTranslation(immediate: true)
                        } label: {
                            Text("重试")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(IslandPalette.skyAccent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(IslandPillButtonStyle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if viewModel.translatedText.isEmpty {
                    Text(viewModel.isTranslating ? "正在请求 Google 翻译..." : "译文将实时显示在这里")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(IslandPalette.textTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView {
                        Text(viewModel.translatedText)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            OceanCardSurface(
                cornerRadius: 12,
                isHovered: !viewModel.translatedText.isEmpty,
                showBottomGlow: true
            )
        )
    }
}
