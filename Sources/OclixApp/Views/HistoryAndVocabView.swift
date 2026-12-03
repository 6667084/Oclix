import AppKit
import OclixCore
import SwiftUI

public struct HistoryView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @State private var query = ""
    @State private var filterKind: HistoryRecordKind? = nil
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var copiedRecordID: UUID? = nil
    @State private var confirmingClearAll = false

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    private var hasActiveFilter: Bool {
        filterKind != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filtered: [HistoryRecord] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return coordinator.history.filter { item in
            if let k = filterKind, item.kind != k { return false }
            if trimmedQuery.isEmpty { return true }
            return item.sourceText.lowercased().contains(trimmedQuery)
                || (item.resultText?.lowercased().contains(trimmedQuery) ?? false)
        }
    }

    public var body: some View {
        let items = filtered
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField(L10n.tr("history.search", language: lang), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120)
                    .accessibilityLabel(L10n.tr("history.search", language: lang))
                    .accessibilityIdentifier("history.search")

                Picker("", selection: $filterKind) {
                    Text(L10n.tr("history.all", language: lang)).tag(HistoryRecordKind?.none)
                    Text(L10n.tr("history.ocr", language: lang)).tag(HistoryRecordKind?.some(.ocr))
                    Text(L10n.tr("history.translate", language: lang)).tag(HistoryRecordKind?.some(.translation))
                    Text(L10n.tr("history.qr", language: lang)).tag(HistoryRecordKind?.some(.qrCode))
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(minWidth: 220, maxWidth: 280)
                .accessibilityLabel(L10n.tr("history.filter_label", language: lang))
                .accessibilityIdentifier("history.filter")

                Button(role: .destructive) {
                    confirmingClearAll = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(coordinator.history.isEmpty && !coordinator.hasUnrecoveredCorruptedHistory)
                .accessibilityLabel(L10n.tr("history.clear", language: lang))
                .accessibilityIdentifier("history.clear")
                .help(L10n.tr("history.clear", language: lang))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if coordinator.hasUnrecoveredCorruptedHistory {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(L10n.tr("history.corrupted_banner", language: lang))
                        .font(.caption)
                    Spacer()
                    if let backupURL = coordinator.corruptedHistoryBackupURL {
                        Button(L10n.tr("history.reveal_backup", language: lang)) {
                            NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }
                    Button(L10n.tr("history.clear", language: lang), role: .destructive) {
                        confirmingClearAll = true
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08))

                Divider()
            }

            if items.isEmpty {
                Group {
                    if !coordinator.history.isEmpty && hasActiveFilter {
                        ContentUnavailableView {
                            Label(L10n.tr("history.no_matches", language: lang), systemImage: "magnifyingglass")
                        } actions: {
                            Button(L10n.tr("history.clear_filter", language: lang)) {
                                query = ""
                                filterKind = nil
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        ContentUnavailableView(
                            L10n.tr("menu.no_history", language: lang),
                            systemImage: "clock"
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { item in
                        historyRow(item)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .confirmationDialog(
            L10n.tr("history.clear_confirm.title", language: lang),
            isPresented: $confirmingClearAll,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("history.clear", language: lang), role: .destructive) {
                coordinator.clearHistory()
            }
            Button(L10n.tr("common.cancel", language: lang), role: .cancel) {}
        } message: {
            Text(L10n.tr("history.clear_confirm.message", language: lang))
        }
    }

    private func historyRow(_ item: HistoryRecord) -> some View {
        let isExpanded = expandedRecordIDs.contains(item.id)
        let isCopied = copiedRecordID == item.id
        let isLongSource = item.sourceText.count > 180 || item.sourceText.components(separatedBy: .newlines).count > 4
        let isLongResult = (item.resultText?.count ?? 0) > 180 || (item.resultText?.components(separatedBy: .newlines).count ?? 0) > 4

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(localizedKindLabel(for: item)) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(item.resultText ?? item.sourceText, forType: .string)
                    copiedRecordID = item.id
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        if copiedRecordID == item.id { copiedRecordID = nil }
                    }
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(isCopied ? .green : .secondary)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel(L10n.tr(isCopied ? "common.copied" : "common.copy", language: lang))
                .help(L10n.tr(isCopied ? "common.copied" : "common.copy", language: lang))

                if coordinator.settings.enableTranslationModule {
                    Button {
                        coordinator.startTextTranslation(
                            item.sourceText,
                            near: NSEvent.mouseLocation,
                            recordHistory: false
                        )
                    } label: {
                        Image(systemName: "translate")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("ocr.send_translate", language: lang))
                    .help(L10n.tr("ocr.send_translate", language: lang))
                }

                Button(role: .destructive) {
                    coordinator.removeHistoryItem(item.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel(L10n.tr("common.delete", language: lang))
                .help(L10n.tr("common.delete", language: lang))
            }

            Text(item.sourceText)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .lineLimit(isExpanded ? nil : 4)

            if let result = item.resultText, !result.isEmpty {
                Text(result)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }

            if isLongSource || isLongResult {
                Button(L10n.tr(isExpanded ? "common.collapse" : "common.expand", language: lang)) {
                    if isExpanded {
                        expandedRecordIDs.remove(item.id)
                    } else {
                        expandedRecordIDs.insert(item.id)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.vertical, 6)
    }

    private func localizedKindLabel(for item: HistoryRecord) -> String {
        switch item.kind {
        case .ocr:
            return L10n.tr("history.ocr", language: lang)
        case .qrCode:
            return L10n.tr("history.qr", language: lang)
        case .translation:
            let src = localizedLanguageDisplay(item.sourceLanguage)
            let dst = localizedLanguageDisplay(item.targetLanguage)
            if !src.isEmpty && !dst.isEmpty {
                return "\(src) → \(dst)"
            }
            return L10n.tr("history.translate", language: lang)
        }
    }

    private func localizedLanguageDisplay(_ code: String?) -> String {
        guard let code, !code.isEmpty else { return "" }
        if let option = SupportedLanguageOption.all.first(where: { $0.code.lowercased() == code.lowercased() }) {
            return option.displayName(language: lang)
        }
        return code
    }
}

public struct VocabularyView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var speech = SpeechService.shared
    @State private var query = ""
    @State private var speakingItemID: UUID? = nil
    @State private var copiedItemID: UUID? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    private var filtered: [VocabularyEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return coordinator.vocabulary }
        return coordinator.vocabulary.filter {
            $0.word.lowercased().contains(trimmed)
                || $0.translation.lowercased().contains(trimmed)
                || $0.definitionSummary.lowercased().contains(trimmed)
        }
    }

    public var body: some View {
        let items = filtered
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField(L10n.tr("vocab.search", language: lang), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 140)
                    .accessibilityLabel(L10n.tr("vocab.search", language: lang))
                    .accessibilityIdentifier("vocab.search")

                Menu {
                    Button(L10n.tr("vocab.export_txt", language: lang)) {
                        coordinator.exportVocabulary(format: .txt)
                    }
                    Button(L10n.tr("vocab.export_csv", language: lang)) {
                        coordinator.exportVocabulary(format: .csv)
                    }
                    Button(L10n.tr("vocab.export_anki", language: lang)) {
                        coordinator.exportVocabulary(format: .ankiTSV)
                    }
                } label: {
                    Label(L10n.tr("vocab.export", language: lang), systemImage: "square.and.arrow.up")
                }
                .fixedSize()
                .disabled(coordinator.vocabulary.isEmpty)
                .accessibilityIdentifier("vocab.export")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if items.isEmpty {
                Group {
                    if !coordinator.vocabulary.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView {
                            Label(L10n.tr("history.no_matches", language: lang), systemImage: "magnifyingglass")
                        } actions: {
                            Button(L10n.tr("history.clear_filter", language: lang)) {
                                query = ""
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        ContentUnavailableView(
                            L10n.tr("vocab.empty", language: lang),
                            systemImage: "star"
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(items) { item in
                        let isThisSpeaking = speech.isSpeaking && speakingItemID == item.id
                        let isCopied = copiedItemID == item.id
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(item.word)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .textSelection(.enabled)
                                    if let phonetic = item.phonetic, !phonetic.isEmpty {
                                        Text(phonetic)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(item.translation)
                                    .font(.system(size: 13))
                                    .textSelection(.enabled)
                                if !item.definitionSummary.isEmpty {
                                    Text(item.definitionSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            Spacer()

                            Button {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString("\(item.word) — \(item.translation)", forType: .string)
                                copiedItemID = item.id
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    if copiedItemID == item.id { copiedItemID = nil }
                                }
                            } label: {
                                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                    .foregroundStyle(isCopied ? .green : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.tr("common.copy", language: lang))
                            .help(L10n.tr("common.copy", language: lang))

                            Button {
                                if isThisSpeaking {
                                    speech.stop()
                                    speakingItemID = nil
                                } else {
                                    speakingItemID = item.id
                                    let voiceLang = item.sourceLanguage ?? DictionaryService.detectLanguageCode(for: item.word)
                                    speech.speak(
                                        item.word,
                                        languageCode: voiceLang,
                                        accent: coordinator.settings.translation.speechAccent
                                    )
                                }
                            } label: {
                                Image(systemName: isThisSpeaking ? "stop.fill" : "speaker.wave.2")
                                    .foregroundStyle(isThisSpeaking ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.tr(isThisSpeaking ? "trans.popup.stop_speak" : "trans.popup.speak", language: lang))
                            .help(L10n.tr(isThisSpeaking ? "trans.popup.stop_speak" : "trans.popup.speak", language: lang))

                            Button(role: .destructive) {
                                coordinator.removeVocabulary(item.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.tr("common.delete", language: lang))
                            .help(L10n.tr("common.delete", language: lang))
                        }
                        .padding(.vertical, 5)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: speech.isSpeaking) { _, speaking in
            if !speaking { speakingItemID = nil }
        }
    }
}
