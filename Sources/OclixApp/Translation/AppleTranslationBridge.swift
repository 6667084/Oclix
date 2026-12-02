import AppKit
import Foundation
import SwiftUI
@preconcurrency import Translation

public enum AppleTranslationError: LocalizedError, Sendable {
    case languagePackNotInstalled(source: String, target: String)
    case unsupportedLanguagePair(source: String, target: String)
    case timedOut
    case cancelled
    case bridgeUnavailable
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .languagePackNotInstalled(let s, let t):
            return "Offline language pack not installed (\(s) -> \(t))."
        case .unsupportedLanguagePair(let s, let t):
            return "Unsupported offline language pair (\(s) -> \(t))."
        case .timedOut:
            return "Apple Translation request timed out."
        case .cancelled:
            return "Translation cancelled."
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

public enum LanguagePackPreparationOutcome: Sendable, Equatable {
    case ready
    case unsupported
    case failed(String)
}

/// Bridges macOS 15's SwiftUI-only `.translationTask` modifier to async/await callers
/// via a hidden non-activating host NSPanel with end-to-end deadlines (covering availability check,
/// queue wait, and execution), job-bound session snapshots, cooperative cancellation,
/// and single-settlement continuation safety.
@MainActor
public final class AppleTranslationBridge {
    public static let shared = AppleTranslationBridge()

    private let state = TranslationBridgeState()
    private var hostPanel: NSPanel?

    private init() {}

    public func ensureStarted() {
        guard hostPanel == nil else { return }
        let panel = NSPanel(
            contentRect: NSRect(x: -10000, y: -10000, width: 24, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.01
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

    /// End-to-end deadline-bounded translation: timeout starts immediately upon entry, covering
    /// availability lookup, queue wait, and `.translationTask` execution.
    public func translate(
        text: String,
        sourceCode: String,
        targetCode: String,
        promptDownloadIfNeeded: Bool = false,
        timeoutSeconds: Double = 15.0
    ) async throws -> String {
        ensureStarted()
        try Task.checkCancellation()

        let deadline = Date().addingTimeInterval(max(2.0, timeoutSeconds))
        let status = try await checkAvailabilityWithDeadline(
            sourceCode: sourceCode,
            targetCode: targetCode,
            deadline: deadline
        )
        try Task.checkCancellation()

        switch status {
        case .unsupported:
            throw AppleTranslationError.unsupportedLanguagePair(source: sourceCode, target: targetCode)
        case .downloadable where !promptDownloadIfNeeded:
            throw AppleTranslationError.languagePackNotInstalled(source: sourceCode, target: targetCode)
        case .installed, .downloadable:
            break
        }

        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0.25 else {
            throw AppleTranslationError.timedOut
        }

        let jobID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.enqueue(
                    jobID: jobID,
                    text: text,
                    source: Locale.Language(identifier: sourceCode),
                    target: Locale.Language(identifier: targetCode),
                    prepareFirst: promptDownloadIfNeeded,
                    deadline: deadline,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { @MainActor in
                self.state.cancel(jobID: jobID)
            }
        }
    }

    private func checkAvailabilityWithDeadline(
        sourceCode: String,
        targetCode: String,
        deadline: Date
    ) async throws -> LanguagePackStatus {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0.2 else { throw AppleTranslationError.timedOut }

        return try await withThrowingTaskGroup(of: LanguagePackStatus.self) { group in
            group.addTask {
                await self.checkAvailability(sourceCode: sourceCode, targetCode: targetCode)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(remaining))
                throw AppleTranslationError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw AppleTranslationError.timedOut
            }
            return first
        }
    }

    /// Triggers macOS system dialog to download a missing offline translation pack, returning a concrete outcome.
    public func prepareLanguagePack(sourceCode: String, targetCode: String) async -> LanguagePackPreparationOutcome {
        ensureStarted()
        let status = await checkAvailability(sourceCode: sourceCode, targetCode: targetCode)
        switch status {
        case .installed:
            return .ready
        case .unsupported:
            return .unsupported
        case .downloadable:
            break
        }

        if let panel = hostPanel {
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 200, y: 200, width: 800, height: 600)
            panel.setFrame(NSRect(x: visible.midX - 180, y: visible.midY - 80, width: 360, height: 160), display: false)
            panel.ignoresMouseEvents = false
            panel.alphaValue = 0.02
            panel.orderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        defer {
            if let panel = hostPanel {
                panel.ignoresMouseEvents = true
                panel.alphaValue = 0.01
                panel.setFrame(NSRect(x: -10000, y: -10000, width: 24, height: 24), display: false)
                panel.orderBack(nil)
            }
        }

        do {
            _ = try await translate(
                text: "Hello",
                sourceCode: sourceCode,
                targetCode: targetCode,
                promptDownloadIfNeeded: true,
                timeoutSeconds: 120.0
            )
            let updatedStatus = await checkAvailability(sourceCode: sourceCode, targetCode: targetCode)
            return updatedStatus == .installed ? .ready : .failed("Language pack download was not completed.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

@MainActor
private final class TranslationBridgeState: ObservableObject {
    struct JobSpec: Sendable {
        let id: UUID
        let text: String
        let sourceCode: String
        let targetCode: String
        let prepareFirst: Bool
    }

    struct PendingJob {
        let spec: JobSpec
        let source: Locale.Language
        let target: Locale.Language
        let deadline: Date
        let continuation: CheckedContinuation<String, Error>
        var deadlineTask: Task<Void, Never>?
    }

    @Published var configuration: TranslationSession.Configuration?
    @Published var activeSessionNonce: UUID = UUID()
    private var activeJob: PendingJob?
    private var queue: [PendingJob] = []

    func enqueue(
        jobID: UUID,
        text: String,
        source: Locale.Language,
        target: Locale.Language,
        prepareFirst: Bool,
        deadline: Date,
        continuation: CheckedContinuation<String, Error>
    ) {
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0.05 {
            continuation.resume(throwing: AppleTranslationError.timedOut)
            return
        }

        let spec = JobSpec(
            id: jobID,
            text: text,
            sourceCode: source.minimalIdentifier,
            targetCode: target.minimalIdentifier,
            prepareFirst: prepareFirst
        )

        // Start end-to-end deadline timer immediately on enqueue so queued jobs also respect total timeout
        let deadlineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.timeout(jobID: jobID)
        }

        let job = PendingJob(
            spec: spec,
            source: source,
            target: target,
            deadline: deadline,
            continuation: continuation,
            deadlineTask: deadlineTask
        )
        queue.append(job)
        processNextIfIdle()
    }

    func activeJobSpec(matchingSessionNonce nonce: UUID) -> JobSpec? {
        guard activeSessionNonce == nonce else { return nil }
        return activeJob?.spec
    }

    func cancel(jobID: UUID) {
        if let idx = queue.firstIndex(where: { $0.spec.id == jobID }) {
            let removed = queue.remove(at: idx)
            removed.deadlineTask?.cancel()
            removed.continuation.resume(throwing: AppleTranslationError.cancelled)
            return
        }
        if activeJob?.spec.id == jobID {
            settleActiveJob(expectedID: jobID, result: .failure(AppleTranslationError.cancelled))
        }
    }

    private func timeout(jobID: UUID) {
        if let idx = queue.firstIndex(where: { $0.spec.id == jobID }) {
            let removed = queue.remove(at: idx)
            removed.deadlineTask?.cancel()
            removed.continuation.resume(throwing: AppleTranslationError.timedOut)
            return
        }
        if activeJob?.spec.id == jobID {
            settleActiveJob(expectedID: jobID, result: .failure(AppleTranslationError.timedOut))
        }
    }

    /// Single-settlement completion guard: resumes the job's CheckedContinuation at most once
    /// and ignores stale callbacks from previously timed-out or cancelled jobs.
    func settleActiveJob(expectedID: UUID, result: Result<String, Error>) {
        guard let job = activeJob, job.spec.id == expectedID else {
            return
        }
        job.deadlineTask?.cancel()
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
        guard activeJob == nil else { return }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if next.deadline.timeIntervalSinceNow <= 0.05 {
                next.deadlineTask?.cancel()
                next.continuation.resume(throwing: AppleTranslationError.timedOut)
                continue
            }
            activeJob = next
            activeSessionNonce = next.spec.id

            if var current = configuration, current.source == next.source, current.target == next.target {
                current.invalidate()
                configuration = current
            } else {
                configuration = TranslationSession.Configuration(source: next.source, target: next.target)
            }
            return
        }
        configuration = nil
    }
}

private struct TranslationBridgeHostView: View {
    @ObservedObject var state: TranslationBridgeState

    var body: some View {
        // Bind SwiftUI view identity to the active job's UUID so `.translationTask` never delivers
        // a late callback from an older job into a newer job's session!
        Color.clear
            .id(state.activeSessionNonce)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .translationTask(state.configuration) { session in
                let capturedNonce = await MainActor.run { state.activeSessionNonce }
                guard let spec = await MainActor.run(body: { state.activeJobSpec(matchingSessionNonce: capturedNonce) }) else {
                    return
                }
                do {
                    if spec.prepareFirst {
                        try await session.prepareTranslation()
                    }
                    try Task.checkCancellation()
                    let response = try await session.translate(spec.text)
                    await MainActor.run {
                        state.settleActiveJob(expectedID: spec.id, result: .success(response.targetText))
                    }
                } catch is CancellationError {
                    await MainActor.run {
                        state.settleActiveJob(expectedID: spec.id, result: .failure(AppleTranslationError.cancelled))
                    }
                } catch {
                    let wrapped = AppleTranslationError.failed(error.localizedDescription)
                    await MainActor.run {
                        state.settleActiveJob(expectedID: spec.id, result: .failure(wrapped))
                    }
                }
            }
    }
}
