import AppKit
import OclixCore
import SwiftUI

public struct HistoryView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @State private var query = ""
    @State private var filterKind: HistoryRecordKind? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    private var filtered: [HistoryRecord] {
        coordinator.history.filter { item in
            if let k = filterKind, item.kind != k { return false }
            if query.trimmingCharacters(in: .whitespaces).isEmpty { return true }
            let q = query.lowercased()
            return item.sourceText.lowercased().contains(q)
                || (item.resultText?.lowercased().contains(q) ?? false)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField(L10n.tr("history.search", language: lang), text: $query)
                    .textFieldStyle(.roundedBorder)

                Picker("", selection: $filterKind) {
                    Text(L10n.tr("history.all", language: lang)).tag(HistoryRecordKind?.none)
                    Text(L10n.tr("history.ocr", language: lang)).tag(HistoryRecordKind?.some(.ocr))
                    Text(L10n.tr("history.translate", language: lang)).tag(HistoryRecordKind?.some(.translation))
                    Text(L10n.tr("history.qr", language: lang)).tag(HistoryRecordKind?.some(.qrCode))
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)

                Button(L10n.tr("history.clear", language: lang), role: .destructive) {
                    coordinator.clearHistory()
                }
                .disabled(coordinator.history.isEmpty && !coordinator.hasUnrecoveredCorruptedHistory)
            }
            .padding(16)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView(
                    L10n.tr("menu.no_history", language: lang),
                    systemImage: "clock.arrow.circlepath"
                )
            } else {
                List {
                    ForEach(filtered) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(
                                    item.kind == .translation
                                        ? "\(item.sourceLanguage ?? "") → \(item.targetLanguage ?? "")"
                                        : item.kind.rawValue.uppercased(),
                                    systemImage: item.kind == .translation ? "translate" : (item.kind == .qrCode ? "qrcode" : "text.viewfinder")
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)

                                Spacer()

                                Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(item.sourceText)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .lineLimit(4)

                            if let result = item.resultText, !result.isEmpty {
                                Text(result)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                    .textSelection(.enabled)
                            }

                            HStack(spacing: 8) {
                                Button(L10n.tr("common.copy", language: lang)) {
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(item.resultText ?? item.sourceText, forType: .string)
                                }
                                .controlSize(.small)

                                Button(L10n.tr("ocr.send_translate", language: lang)) {
                                    coordinator.startTextTranslation(item.sourceText, near: NSEvent.mouseLocation)
                                }
                                .controlSize(.small)
                                .disabled(!coordinator.settings.enableTranslationModule)

                                Spacer()

                                Button(role: .destructive) {
                                    coordinator.removeHistoryItem(item.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }
}

public struct VocabularyView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @State private var query = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    private var filtered: [VocabularyEntry] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return coordinator.vocabulary }
        let q = query.lowercased()
        return coordinator.vocabulary.filter {
            $0.word.lowercased().contains(q)
                || $0.translation.lowercased().contains(q)
                || $0.definitionSummary.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField(L10n.tr("vocab.search", language: lang), text: $query)
                    .textFieldStyle(.roundedBorder)

                Button(L10n.tr("vocab.export_txt", language: lang)) {
                    coordinator.exportVocabulary(format: .txt)
                }
                .disabled(coordinator.vocabulary.isEmpty)

                Button(L10n.tr("vocab.export_csv", language: lang)) {
                    coordinator.exportVocabulary(format: .csv)
                }
                .disabled(coordinator.vocabulary.isEmpty)

                Button(L10n.tr("vocab.export_anki", language: lang)) {
                    coordinator.exportVocabulary(format: .ankiTSV)
                }
                .buttonStyle(.borderedProminent)
                .disabled(coordinator.vocabulary.isEmpty)
            }
            .padding(16)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView(
                    L10n.tr("vocab.empty", language: lang),
                    systemImage: "star.square.on.square"
                )
            } else {
                List {
                    ForEach(filtered) { item in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(item.word)
                                        .font(.system(size: 15, weight: .bold))
                                    if let phonetic = item.phonetic {
                                        Text(phonetic)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(item.translation)
                                    .font(.system(size: 13.5, weight: .medium))
                                if !item.definitionSummary.isEmpty {
                                    Text(item.definitionSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button {
                                // Respect stored source language or auto-detect instead of hardcoding English
                                let voiceLang = item.sourceLanguage ?? DictionaryService.detectLanguageCode(for: item.word)
                                SpeechService.shared.speak(
                                    item.word,
                                    languageCode: voiceLang,
                                    accent: coordinator.settings.translation.speechAccent
                                )
                            } label: {
                                Image(systemName: "speaker.wave.2")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                coordinator.removeVocabulary(item.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }
}
