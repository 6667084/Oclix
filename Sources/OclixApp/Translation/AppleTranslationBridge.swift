import AppKit
import Foundation
import SwiftUI
@preconcurrency import Translation

public enum AppleTranslationError: LocalizedError, Sendable {
    case languagePackNotInstalled(source: String, target: String)
    case unsupportedLanguagePair(source: String, target: String)
    case bridgeUnavailable
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .languagePackNotInstalled(let s, let t):
            return "Offline language pack not installed (\(s) -> \(t))."
        case .unsupportedLanguagePair(let s, let t):
            return "Unsupported offline language pair (\(s) -> \(t))."
        case .bridgeUnavailable:
            return "Apple Translation host bridge is unavailable."
        case .failed(let msg):
            return msg
        }
    }
}

public enum LanguagePackStatus: Sendable, Equatable {
    case installed
    case downloadable
    case unsupported
}

/// Bridges macOS 15's SwiftUI-only `.translationTask` modifier to async/await callers
/// via a tiny, hidden, non-activating host NSPanel.
@MainActor
public final class AppleTranslationBridge {
    public static let shared = AppleTranslationBridge()

    private let state = TranslationBridgeState()
    private var hostPanel: NSPanel?

    private init() {}

    public func ensureStarted() {
        guard hostPanel == nil else { return }
        let panel = NSPanel(
            contentRect: NSRect(x: -10000, y: -10000, width: 2, height: 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.001
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: TranslationBridgeHostView(state: state))
        panel.orderBack(nil)
        self.hostPanel = panel
    }

    public func checkAvailability(sourceCode: String, targetCode: String) async -> LanguagePackStatus {
        let availability = LanguageAvailability()
        let src = Locale.Language(identifier: sourceCode)
        let dst = Locale.Language(identifier: targetCode)
        let status = await availability.status(from: src, to: dst)
        switch status {
        case .installed:
            return .installed
        case .supported:
            return .downloadable
        case .unsupported:
            return .unsupported
        @unknown default:
            return .unsupported
        }
    }

    public func translate(
        text: String,
        sourceCode: String,
        targetCode: String,
        promptDownloadIfNeeded: Bool = false
    ) async throws -> String {
        ensureStarted()

        let status = await checkAvailability(sourceCode: sourceCode, targetCode: targetCode)
        switch status {
        case .unsupported:
            throw AppleTranslationError.unsupportedLanguagePair(source: sourceCode, target: targetCode)
        case .downloadable where !promptDownloadIfNeeded:
            throw AppleTranslationError.languagePackNotInstalled(source: sourceCode, target: targetCode)
        case .installed, .downloadable:
            break
        }

        return try await withCheckedThrowingContinuation { continuation in
            state.enqueue(
                text: text,
                source: Locale.Language(identifier: sourceCode),
                target: Locale.Language(identifier: targetCode),
                prepareFirst: promptDownloadIfNeeded,
                continuation: continuation
            )
        }
    }

    /// Triggers macOS system dialog to download a missing offline translation pack.
    public func requestLanguagePackDownload(sourceCode: String, targetCode: String) {
        ensureStarted()
        if let panel = hostPanel {
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 200, y: 200, width: 800, height: 600)
            panel.setFrameOrigin(NSPoint(x: visible.midX, y: visible.midY))
            panel.orderFront(nil)
        }

        Task { @MainActor in
            _ = try? await translate(
                text: "Hello",
                sourceCode: sourceCode,
                targetCode: targetCode,
                promptDownloadIfNeeded: true
            )
            hostPanel?.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        }
    }
}

@MainActor
private final class TranslationBridgeState: ObservableObject {
    struct JobSpec: Sendable {
        let text: String
        let prepareFirst: Bool
    }

    struct PendingJob {
        let spec: JobSpec
        let source: Locale.Language
        let target: Locale.Language
        let continuation: CheckedContinuation<String, Error>
    }

    @Published var configuration: TranslationSession.Configuration?
    private var activeJob: PendingJob?
    private var queue: [PendingJob] = []

    func enqueue(
        text: String,
        source: Locale.Language,
        target: Locale.Language,
        prepareFirst: Bool,
        continuation: CheckedContinuation<String, Error>
    ) {
        let job = PendingJob(
            spec: JobSpec(text: text, prepareFirst: prepareFirst),
            source: source,
            target: target,
            continuation: continuation
        )
        queue.append(job)
        processNextIfIdle()
    }

    func currentJobSpec() -> JobSpec? {
        activeJob?.spec
    }

    func finishActiveJob(result: Result<String, Error>) {
        guard let job = activeJob else { return }
        activeJob = nil
        switch result {
        case .success(let translated):
            job.continuation.resume(returning: translated)
        case .failure(let error):
            job.continuation.resume(throwing: error)
        }
        processNextIfIdle()
    }

    private func processNextIfIdle() {
        guard activeJob == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        activeJob = next

        if var current = configuration, current.source == next.source, current.target == next.target {
            current.invalidate()
            configuration = current
        } else {
            configuration = TranslationSession.Configuration(source: next.source, target: next.target)
        }
    }
}

private struct TranslationBridgeHostView: View {
    @ObservedObject var state: TranslationBridgeState

    var body: some View {
        Color.clear
            .frame(width: 2, height: 2)
            .translationTask(state.configuration) { session in
                guard let spec = await MainActor.run(body: { state.currentJobSpec() }) else {
                    return
                }
                do {
                    if spec.prepareFirst {
                        try await session.prepareTranslation()
                    }
                    let response = try await session.translate(spec.text)
                    await MainActor.run {
                        state.finishActiveJob(result: .success(response.targetText))
                    }
                } catch {
                    let wrapped = AppleTranslationError.failed(error.localizedDescription)
                    await MainActor.run {
                        state.finishActiveJob(result: .failure(wrapped))
                    }
                }
            }
    }
}
