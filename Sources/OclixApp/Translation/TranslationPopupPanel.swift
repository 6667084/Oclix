import AppKit
import Foundation
import OclixCore
import SwiftUI

@MainActor
private final class TranslationCardViewModel: ObservableObject {
    @Published var result: TranslationResult
    @Published var language: AppLanguage
    @Published var speechAccent: SpeechAccent
    @Published var isLoading: Bool
    @Published var isPinned: Bool
    @Published var isSaved: Bool
    @Published var copiedTarget: Bool = false
    @Published var copiedSource: Bool = false
    @Published var copiedEngineID: String? = nil
    @Published var isSourceExpanded: Bool = false
    @Published var isDownloadingPack: Bool = false
    @Published var downloadFeedback: String?
    @Published var cachedWords: [String] = []

    var onPinToggle: (Bool) -> Void = { _ in }
    var onSaveVocab: () -> Bool = { false }
    var onDownloadLangPack: () async -> LanguagePackPreparationOutcome = { .unsupported }
    var onDoubleClickWord: (String) -> Void = { _ in }
    var onClose: () -> Void = {}

    init(
        result: TranslationResult,
        language: AppLanguage,
        speechAccent: SpeechAccent,
        isLoading: Bool,
        isPinned: Bool,
        isSaved: Bool
    ) {
        self.result = result
        self.language = language
        self.speechAccent = speechAccent
        self.isLoading = isLoading
        self.isPinned = isPinned
        self.isSaved = isSaved
        self.cachedWords = Self.extractInteractiveWords(from: result.sourceText, isSingleWord: result.isSingleWord, isLoading: isLoading)
    }

    func update(
        result: TranslationResult,
        language: AppLanguage,
        speechAccent: SpeechAccent,
        isLoading: Bool,
        isSaved: Bool,
        preserveInteractionState: Bool = false
    ) {
        self.result = result
        self.language = language
        self.speechAccent = speechAccent
        self.isLoading = isLoading
        self.isSaved = isSaved
        if !preserveInteractionState {
            self.copiedTarget = false
            self.copiedSource = false
            self.copiedEngineID = nil
            self.isSourceExpanded = false
            self.isDownloadingPack = false
            self.downloadFeedback = nil
        }
        self.cachedWords = Self.extractInteractiveWords(from: result.sourceText, isSingleWord: result.isSingleWord, isLoading: isLoading)
    }

    static func extractInteractiveWords(from text: String, isSingleWord: Bool, isLoading: Bool) -> [String] {
        guard !isSingleWord && !isLoading else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { sub, _, _, _ in
            guard let w = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return }
            let isCJKWord = w.contains(where: { TextFormatting.isCJK($0) })
            let isAlphaWord = w.count >= 2 && w.allSatisfy({ $0.isLetter || $0 == "-" })
            guard isCJKWord || isAlphaWord else { return }
            let key = w.lowercased()
            if seen.insert(key).inserted {
                result.append(w)
            }
        }
        return Array(result.prefix(24))
    }
}

@MainActor
public final class TranslationPopupController {
    private var activePanel: TranslationFloatingPanel?
    private var activeViewModel: TranslationCardViewModel?
    private var activePanelID: UUID?
    private var activeRequestID: UUID?
    private var activeHoverSessionID: UUID?
    private var activeUserMovedOrigin: CGPoint?
    private var pinnedPanels: [UUID: (panel: TranslationFloatingPanel, vm: TranslationCardViewModel)] = [:]
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?

    public var onDoubleClickWord: ((String, CGPoint) -> Void)?
    public var onToggleVocabulary: ((TranslationResult) -> Bool)?
    public var isWordSaved: ((String) -> Bool)?
    public var onRetryAfterLanguagePackDownload: ((String, CGPoint, UUID) -> Void)?
    public var onActiveDismissed: ((UUID?) -> Void)?
    public var onActivePinned: (() -> Void)?

    public init() {}

    public func containsScreenPoint(_ point: CGPoint) -> Bool {
        if let active = activePanel, active.frame.insetBy(dx: -16, dy: -16).contains(point) {
            return true
        }
        return pinnedPanels.values.contains { $0.panel.frame.contains(point) }
    }

    public func showLoading(
        near anchorInAppKit: CGPoint,
        sourcePreview: String,
        language: AppLanguage,
        requestID: UUID,
        hoverSessionID: UUID? = nil,
        isSingleWord: Bool? = nil,
        engineCount: Int = 1
    ) {
        let singleWord = isSingleWord ?? TextFormatting.isLikelySingleWord(sourcePreview)
        let placeholderOutputs: [EngineTranslationOutput] = engineCount > 1
            ? (0..<min(4, engineCount)).map { idx in
                EngineTranslationOutput(
                    engine: TranslationEngineKind.allCases[idx % TranslationEngineKind.allCases.count],
                    engineName: "…",
                    isLoading: true
                )
            }
            : []
        let placeholder = TranslationResult(
            sourceText: sourcePreview,
            translatedText: L10n.tr("trans.popup.translating", language: language),
            sourceLanguageCode: "…",
            targetLanguageCode: "…",
            engineUsed: "Oclix",
            engineOutputs: placeholderOutputs,
            isSingleWord: singleWord
        )
        present(
            result: placeholder,
            near: anchorInAppKit,
            language: language,
            speechAccent: .american,
            requestID: requestID,
            hoverSessionID: hoverSessionID,
            isLoading: true
        )
    }

    public func present(
        result: TranslationResult,
        near anchorInAppKit: CGPoint,
        language: AppLanguage,
        speechAccent: SpeechAccent,
        requestID: UUID,
        hoverSessionID: UUID? = nil,
        isLoading: Bool = false
    ) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorInAppKit) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let cardWidth: CGFloat = result.isSingleWord ? 380 : 460
        let cardHeight: CGFloat = estimateHeight(for: result)

        let clamped = ScreenCoordinateMapper.clampPopupOrigin(
            anchorInAppKit: Point2D(x: anchorInAppKit.x, y: anchorInAppKit.y),
            popupSize: (width: Double(cardWidth), height: Double(cardHeight)),
            visibleFrame: Rect2D(
                x: visible.origin.x,
                y: visible.origin.y,
                width: visible.width,
                height: visible.height
            )
        )

        let isUpdatingSameRequest = (activePanel != nil && activeRequestID == requestID)
        let targetOrigin: CGPoint
        if isUpdatingSameRequest, let existing = activePanel {
            // Preserve the user's current screen & top-left corner (even if dragged to a secondary display during loading)
            let activeVisible = existing.screen?.visibleFrame ?? visible
            let topY = existing.frame.maxY
            let x = min(max(existing.frame.origin.x, activeVisible.minX + 8), activeVisible.maxX - cardWidth - 8)
            let y = min(max(topY - cardHeight, activeVisible.minY + 8), activeVisible.maxY - cardHeight - 8)
            targetOrigin = CGPoint(x: x, y: y)
        } else {
            activeUserMovedOrigin = nil
            targetOrigin = CGPoint(x: clamped.x, y: clamped.y)
        }

        let frame = NSRect(origin: targetOrigin, size: CGSize(width: cardWidth, height: cardHeight))
        let savedInitial = result.isPersistableResult ? (isWordSaved?(result.sourceText) ?? false) : false

        let panel: TranslationFloatingPanel
        let vm: TranslationCardViewModel
        let panelID: UUID

        if let existing = activePanel, let existingVM = activeViewModel, let existingID = activePanelID {
            panel = existing
            vm = existingVM
            panelID = existingID
            vm.update(
                result: result,
                language: language,
                speechAccent: speechAccent,
                isLoading: isLoading,
                isSaved: savedInitial,
                preserveInteractionState: isUpdatingSameRequest
            )
            panel.setFrame(frame, display: true)
        } else {
            panelID = UUID()
            panel = TranslationFloatingPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.allowsToolTipsWhenApplicationIsInactive = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            vm = TranslationCardViewModel(
                result: result,
                language: language,
                speechAccent: speechAccent,
                isLoading: isLoading,
                isPinned: false,
                isSaved: savedInitial
            )
            panel.contentView = NSHostingView(rootView: TranslationCardView(model: vm))
            activePanel = panel
            activeViewModel = vm
            activePanelID = panelID
        }

        activeRequestID = requestID
        activeHoverSessionID = hoverSessionID

        vm.onPinToggle = { [weak self, weak panel, weak vm] pinned in
            guard let self, let panel, let vm else { return }
            if pinned {
                if panel === self.activePanel {
                    self.pinnedPanels[panelID] = (panel, vm)
                    self.activePanel = nil
                    self.activeViewModel = nil
                    self.activePanelID = nil
                    self.activeRequestID = nil
                    self.activeHoverSessionID = nil
                    self.syncDismissMonitors()
                    self.onActivePinned?()
                }
            } else {
                // Unpinning returns the card to active unpinned management instead of abruptly closing it!
                if let entry = self.pinnedPanels.removeValue(forKey: panelID) {
                    if self.activePanel !== entry.panel {
                        self.dismissUnpinned()
                    }
                    self.activePanel = entry.panel
                    self.activeViewModel = entry.vm
                    self.activePanelID = panelID
                    self.activeRequestID = nil
                    self.activeHoverSessionID = nil
                    self.syncDismissMonitors()
                }
            }
        }
        vm.onSaveVocab = { [weak self, weak vm] in
            guard let cur = vm?.result, cur.isPersistableResult else { return false }
            return self?.onToggleVocabulary?(cur) ?? false
        }
        vm.onDownloadLangPack = { [weak self, weak vm, weak panel] in
            guard let cur = vm?.result else { return .unsupported }
            let outcome = await AppleTranslationBridge.shared.prepareLanguagePack(
                sourceCode: cur.sourceLanguageCode,
                targetCode: cur.targetLanguageCode
            )
            await PermissionManager.shared.refreshAll(
                force: true,
                translationSource: cur.sourceLanguageCode,
                translationTarget: cur.targetLanguageCode
            )
            if outcome == .ready {
                TranslationCoordinator.shared.clearCache()
                if let self, self.activeRequestID == requestID {
                    let retryAnchor = panel.map { CGPoint(x: $0.frame.midX, y: $0.frame.maxY) } ?? anchorInAppKit
                    self.onRetryAfterLanguagePackDownload?(cur.sourceText, retryAnchor, requestID)
                }
            }
            return outcome
        }
        vm.onDoubleClickWord = { [weak self, weak panel] word in
            let anchor = panel?.frame.origin ?? anchorInAppKit
            self?.onDoubleClickWord?(word, CGPoint(x: anchor.x + 24, y: anchor.y + 40))
        }
        vm.onClose = { [weak self, weak panel] in
            guard let self, let panel else { return }
            SpeechService.shared.stop()
            if panel === self.activePanel {
                self.dismissUnpinned()
            } else {
                let removed = self.pinnedPanels.removeValue(forKey: panelID)
                panel.orderOut(nil)
                DispatchQueue.main.async {
                    _ = removed
                    _ = panel
                }
            }
        }

        panel.orderFrontRegardless()
        syncDismissMonitors()
    }

    public func dismissUnpinned() {
        let hadActive = activePanel != nil
        let dismissedID = activeRequestID
        let retiringPanel = activePanel
        let retiringVM = activeViewModel
        retiringPanel?.orderOut(nil)
        activePanel = nil
        activeViewModel = nil
        activePanelID = nil
        activeRequestID = nil
        activeHoverSessionID = nil
        syncDismissMonitors()
        if let retiringPanel {
            // Defer panel & hosting view deallocation until the current AppKit/SwiftUI event finishes unwinding
            DispatchQueue.main.async {
                _ = retiringPanel
                _ = retiringVM
            }
        }
        if hadActive {
            SpeechService.shared.stop()
            onActiveDismissed?(dismissedID)
        }
    }

    public func dismissAll() {
        dismissUnpinned()
        let retiringPinned = Array(pinnedPanels.values)
        for entry in retiringPinned {
            entry.panel.orderOut(nil)
        }
        pinnedPanels.removeAll()
        if !retiringPinned.isEmpty {
            DispatchQueue.main.async {
                _ = retiringPinned
            }
        }
    }

    public func dismissIfOwnedByHoverSession(_ sessionID: UUID) {
        guard activeHoverSessionID == sessionID else { return }
        dismissUnpinned()
    }

    public func dismissIfMatchingRequestID(_ requestID: UUID) {
        guard activeRequestID == requestID else { return }
        dismissUnpinned()
    }

    private func syncDismissMonitors() {
        if activePanel == nil {
            if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
            if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
            if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
            return
        }

        if globalClickMonitor == nil {
            globalClickMonitor = Self.addGlobalClickMonitor { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let panel = self.activePanel else { return }
                    if !panel.frame.contains(NSEvent.mouseLocation) {
                        self.dismissUnpinned()
                    }
                }
            }
        }

        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let panel = self.activePanel else { return event }
                if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismissUnpinned()
                }
                return event
            }
        }

        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.activePanel != nil else { return event }
                if event.keyCode == 53 { // ESC
                    self.dismissUnpinned()
                    return nil
                }
                return event
            }
        }
    }

    private nonisolated static func addGlobalClickMonitor(
        handler: @escaping @Sendable () -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            handler()
        }
    }

    private func estimateHeight(for result: TranslationResult) -> CGFloat {
        var h: CGFloat = 186
        if result.engineOutputs.count > 1 {
            var blockHeight: CGFloat = 0
            for output in result.engineOutputs.prefix(4) {
                let textLen = max(output.translatedText.count, output.errorMessage?.count ?? 0)
                let lines = max(1, min(4, Int(ceil(Double(textLen) / 34.0))))
                blockHeight += CGFloat(44 + lines * 20)
            }
            h += blockHeight
        } else {
            let targetLines = max(1, Int(ceil(Double(result.translatedText.count) / 36.0)))
            if targetLines > 2 {
                h += CGFloat(min(180, (targetLines - 2) * 20))
            }
        }
        if let senses = result.dictionaryEntry?.senses, !senses.isEmpty {
            h += CGFloat(min(4, senses.count) * 42 + 30)
        }
        if !result.isSingleWord && result.sourceText.count > 40 {
            h += 44
        }
        if result.needsLanguagePackDownload || result.isError {
            h += 68
        }
        return min(580, max(196, h))
    }
}

private final class TranslationFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct TranslationCardView: View {
    @ObservedObject var model: TranslationCardViewModel
    @ObservedObject private var speech = SpeechService.shared

    private func displayLang(_ code: String) -> String {
        if code == "…" { return "…" }
        if let opt = SupportedLanguageOption.all.first(where: { $0.code == code }) {
            return opt.displayName(language: model.language)
        }
        return code
    }

    var body: some View {
        let result = model.result
        let language = model.language
        let isLongSource = !result.isSingleWord && result.sourceText.count > 120

        VStack(alignment: .leading, spacing: 10) {
            // Header bar
            HStack(spacing: 8) {
                Image(systemName: "translate")
                    .foregroundStyle(Color.accentColor)
                    .font(.system(size: 13, weight: .semibold))

                Text("\(displayLang(result.sourceLanguageCode)) → \(displayLang(result.targetLanguageCode))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("· \(result.engineUsed)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()

                Spacer(minLength: 4)

                Button {
                    if speech.isSpeaking {
                        speech.stop()
                    } else {
                        speech.speak(
                            result.sourceText,
                            languageCode: result.sourceLanguageCode,
                            accent: model.speechAccent
                        )
                    }
                } label: {
                    Image(systemName: speech.isSpeaking ? "stop.circle.fill" : "speaker.wave.2")
                        .foregroundStyle(speech.isSpeaking ? Color.accentColor : .secondary)
                        .font(.system(size: 12.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(model.isLoading)
                .help(L10n.tr(speech.isSpeaking ? "trans.popup.stop_speak" : "trans.popup.speak", language: language))
                .accessibilityLabel(L10n.tr(speech.isSpeaking ? "trans.popup.stop_speak" : "trans.popup.speak", language: language))

                Button {
                    model.isSaved = model.onSaveVocab()
                } label: {
                    Image(systemName: model.isSaved ? "star.fill" : "star")
                        .foregroundStyle(model.isSaved ? Color(red: 0.85, green: 0.58, blue: 0.0) : .secondary)
                        .font(.system(size: 12.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(!result.isPersistableResult)
                .help(L10n.tr(model.isSaved ? "trans.popup.saved_vocab" : "trans.popup.save_vocab", language: language))
                .accessibilityLabel(L10n.tr(model.isSaved ? "trans.popup.saved_vocab" : "trans.popup.save_vocab", language: language))

                Button {
                    model.isPinned.toggle()
                    model.onPinToggle(model.isPinned)
                } label: {
                    Image(systemName: model.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.isPinned ? Color.accentColor : .secondary)
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(model.isLoading)
                .help(L10n.tr("trans.popup.pin", language: language))
                .accessibilityLabel(L10n.tr("trans.popup.pin", language: language))

                Button(action: model.onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("ocr.close", language: language))
                .accessibilityLabel(L10n.tr("ocr.close", language: language))
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Source text (collapsed to 3 lines for long paragraphs so translation is ALWAYS visible immediately!)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(result.sourceText)
                                .font(.system(size: result.isSingleWord ? 16 : 13, weight: result.isSingleWord ? .bold : .medium))
                                .textSelection(.enabled)
                                .lineLimit(isLongSource && !model.isSourceExpanded ? 3 : nil)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if let phonetic = result.dictionaryEntry?.phonetic {
                                Text(phonetic)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if isLongSource {
                            Button(L10n.tr(model.isSourceExpanded ? "common.collapse" : "common.expand", language: language)) {
                                model.isSourceExpanded.toggle()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        if !model.cachedWords.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 4) {
                                    ForEach(model.cachedWords, id: \.self) { word in
                                        Button {
                                            model.onDoubleClickWord(word)
                                        } label: {
                                            Text(word)
                                                .font(.system(size: 11))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.tr("trans.popup.click_word_hint", language: language))
                                    }
                                }
                            }
                        }
                    }

                    // Translated result: multi-engine stacked comparison or clean single-engine block
                    if result.engineOutputs.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(result.engineOutputs) { output in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(output.engineName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                        if let ms = output.latencyMs, !output.isLoading {
                                            Text("\(ms) ms")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer(minLength: 4)
                                        if output.hasSuccessfulText {
                                            let isCopied = model.copiedEngineID == output.id
                                            Button {
                                                copyToClipboard(output.translatedText)
                                                model.copiedEngineID = output.id
                                                Task { @MainActor in
                                                    try? await Task.sleep(for: .seconds(1.5))
                                                    if model.copiedEngineID == output.id {
                                                        model.copiedEngineID = nil
                                                    }
                                                }
                                            } label: {
                                                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(isCopied ? Color.green : Color.secondary)
                                                    .frame(width: 20, height: 18)
                                            }
                                            .buttonStyle(.plain)
                                            .help(L10n.tr(isCopied ? "common.copied" : "common.copy", language: language))
                                            .accessibilityLabel("\(output.engineName) \(L10n.tr(isCopied ? "common.copied" : "common.copy", language: language))")
                                        }
                                    }

                                    if output.isLoading {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.small)
                                            Text(L10n.tr("trans.popup.translating", language: language))
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    } else if output.isError, let errMsg = output.errorMessage {
                                        HStack(alignment: .top, spacing: 6) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.orange)
                                            Text(errMsg)
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    } else {
                                        Text(output.translatedText)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(10)
                                .background(
                                    output.isError ? Color.orange.opacity(0.08) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                            }
                        }
                    } else if result.isError, let errMsg = result.errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(errMsg)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            if model.isLoading {
                                ProgressView().controlSize(.small)
                            }
                            Text(result.translatedText)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if result.needsLanguagePackDownload {
                        HStack(spacing: 8) {
                            Button {
                                model.isDownloadingPack = true
                                model.downloadFeedback = L10n.tr("trans.lang_pack_downloading", language: language)
                                Task {
                                    let outcome = await model.onDownloadLangPack()
                                    model.isDownloadingPack = false
                                    switch outcome {
                                    case .ready:
                                        model.downloadFeedback = L10n.tr("trans.lang_pack_ready", language: language)
                                    case .unsupported:
                                        model.downloadFeedback = L10n.tr("perm.status.unsupported", language: language)
                                    case .failed(let msg):
                                        model.downloadFeedback = L10n.tr("trans.lang_pack_failed", language: language, msg)
                                    }
                                }
                            } label: {
                                Label(L10n.tr("trans.popup.download_lang_pack", language: language), systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(model.isDownloadingPack)

                            if model.isDownloadingPack {
                                ProgressView().controlSize(.small)
                            }
                        }

                        if let feedback = model.downloadFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Dictionary POS senses
                    if let dict = result.dictionaryEntry, !dict.senses.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("trans.popup.dictionary", language: language))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)

                            ForEach(dict.senses) { sense in
                                HStack(alignment: .top, spacing: 6) {
                                    if !sense.partOfSpeech.isEmpty {
                                        Text(sense.partOfSpeech)
                                            .font(.system(size: 11, weight: .bold, design: .serif))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 34, alignment: .leading)
                                    }
                                    Text(sense.definitions.joined(separator: " · "))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }

            // Footer actions
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                Button {
                    copyToClipboard(result.sourceText)
                    model.copiedSource = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        model.copiedSource = false
                    }
                } label: {
                    Text(model.copiedSource ? "✓" : L10n.tr("trans.popup.copy_source", language: language))
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isLoading && result.engineOutputs.isEmpty)
                .accessibilityLabel(L10n.tr(model.copiedSource ? "common.copied" : "trans.popup.copy_source", language: language))

                Button {
                    copyToClipboard(result.translatedText)
                    model.copiedTarget = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        model.copiedTarget = false
                    }
                } label: {
                    Text(model.copiedTarget ? "✓" : L10n.tr("trans.popup.copy_result", language: language))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!result.isPersistableResult)
                .accessibilityLabel(L10n.tr(model.copiedTarget ? "common.copied" : "trans.popup.copy_result", language: language))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
