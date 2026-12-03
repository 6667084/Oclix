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
/// via a lazily created hidden host NSPanel with true non-blocking deadlines, availability caching,
/// serialized language-pack preparation, cooperative cancellation, and single-settlement continuations.
@MainActor
public final class AppleTranslationBridge {
    public static let shared = AppleTranslationBridge()

    private let state = TranslationBridgeState()
    private var hostPanel: NSPanel?
    private var availabilityCache: [String: (status: LanguagePackStatus, checkedAt: Date)] = [:]
    private var inFlightPrepareTasks: [String: Task<LanguagePackPreparationOutcome, Never>] = [:]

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
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: TranslationBridgeHostView(state: state))
        panel.orderBack(nil)
        self.hostPanel = panel
    }

    public func shutdown() {
        for task in inFlightPrepareTasks.values {
            task.cancel()
        }
        inFlightPrepareTasks.removeAll()
        state.cancelAll()
        let retiring = hostPanel
        retiring?.orderOut(nil)
        hostPanel = nil
        if let retiring {
            DispatchQueue.main.async { _ = retiring }
        }
    }

    public func invalidateAvailabilityCache() {
        availabilityCache.removeAll()
    }

    public func checkAvailability(sourceCode: String, targetCode: String, forceRefresh: Bool = false) async -> LanguagePackStatus {
        let key = "\(sourceCode)->\(targetCode)"
        if !forceRefresh,
           let cached = availabilityCache[key],
           Date().timeIntervalSince(cached.checkedAt) < (cached.status == .installed ? 120.0 : 10.0) {
            return cached.status
        }
        let availability = LanguageAvailability()
        let src = Locale.Language(identifier: sourceCode)
        let dst = Locale.Language(identifier: targetCode)
        let status = await availability.status(from: src, to: dst)
        let mapped: LanguagePackStatus
        switch status {
        case .installed:
            mapped = .installed
        case .supported:
            mapped = .downloadable
        case .unsupported:
            mapped = .unsupported
        @unknown default:
            mapped = .unsupported
        }
        availabilityCache[key] = (mapped, Date())
        return mapped
    }

    /// End-to-end deadline-bounded translation: timeout starts immediately upon entry, covering
    /// availability lookup (with true non-blocking timeout race), queue wait, and `.translationTask` execution.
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
        let status = try await checkAvailabilityWithHardDeadline(
            sourceCode: sourceCode,
            targetCode: targetCode,
            forceRefresh: promptDownloadIfNeeded,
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

    /// Truly non-blocking deadline race: returns immediately on timeout even if system `LanguageAvailability` XPC hangs.
    private func checkAvailabilityWithHardDeadline(
        sourceCode: String,
        targetCode: String,
        forceRefresh: Bool,
        deadline: Date
    ) async throws -> LanguagePackStatus {
        let key = "\(sourceCode)->\(targetCode)"
        if !forceRefresh,
           let cached = availabilityCache[key],
           Date().timeIntervalSince(cached.checkedAt) < (cached.status == .installed ? 120.0 : 10.0) {
            return cached.status
        }

        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0.2 else { throw AppleTranslationError.timedOut }

        final class SingleSettleBox: @unchecked Sendable {
            private let lock = NSLock()
            private var settled = false
            private var continuation: CheckedContinuation<LanguagePackStatus, Error>?
            private var pendingResult: Result<LanguagePackStatus, Error>?

            func setContinuation(_ c: CheckedContinuation<LanguagePackStatus, Error>) {
                lock.lock()
                if let pending = pendingResult {
                    pendingResult = nil
                    settled = true
                    lock.unlock()
                    c.resume(with: pending)
                    return
                }
                continuation = c
                lock.unlock()
            }

            func resolve(_ result: Result<LanguagePackStatus, Error>) {
                lock.lock()
                guard !settled else {
                    lock.unlock()
                    return
                }
                if let c = continuation {
                    settled = true
                    continuation = nil
                    lock.unlock()
                    c.resume(with: result)
                } else {
                    settled = true
                    pendingResult = result
                    lock.unlock()
                }
            }
        }

        let box = SingleSettleBox()
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(remaining))
            box.resolve(.failure(AppleTranslationError.timedOut))
        }
        let probeTask = Task { @MainActor in
            let s = await self.checkAvailability(sourceCode: sourceCode, targetCode: targetCode, forceRefresh: forceRefresh)
            timeoutTask.cancel()
            box.resolve(.success(s))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                box.setContinuation(cont)
            }
        } onCancel: {
            timeoutTask.cancel()
            probeTask.cancel()
            box.resolve(.failure(CancellationError()))
        }
    }

    /// Triggers macOS system dialog to download a missing offline translation pack with per-language-pair concurrency isolation.
    public func prepareLanguagePack(sourceCode: String, targetCode: String) async -> LanguagePackPreparationOutcome {
        let pairKey = "\(sourceCode)->\(targetCode)"
        if let existing = inFlightPrepareTasks[pairKey] {
            return await existing.value
        }

        let task = Task<LanguagePackPreparationOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .failed("Bridge released.") }
            defer { self.inFlightPrepareTasks.removeValue(forKey: pairKey) }

            self.ensureStarted()
            let status = await self.checkAvailability(sourceCode: sourceCode, targetCode: targetCode, forceRefresh: true)
            switch status {
            case .installed:
                return .ready
            case .unsupported:
                return .unsupported
            case .downloadable:
                break
            }

            if let panel = self.hostPanel {
                let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 200, y: 200, width: 800, height: 600)
                panel.setFrame(NSRect(x: visible.midX - 180, y: visible.midY - 80, width: 360, height: 160), display: false)
                panel.ignoresMouseEvents = false
                panel.alphaValue = 0.02
                panel.orderFront(nil)
                NSApp.activate(ignoringOtherApps: false)
            }

            defer {
                if let panel = self.hostPanel {
                    panel.ignoresMouseEvents = true
                    panel.alphaValue = 0.01
                    panel.setFrame(NSRect(x: -10000, y: -10000, width: 24, height: 24), display: false)
                    panel.orderBack(nil)
                }
                self.invalidateAvailabilityCache()
            }

            do {
                _ = try await self.translate(
                    text: "Hello",
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    promptDownloadIfNeeded: true,
                    timeoutSeconds: 120.0
                )
                let updatedStatus = await self.checkAvailability(sourceCode: sourceCode, targetCode: targetCode, forceRefresh: true)
                return updatedStatus == .installed ? .ready : .failed("Language pack download was not completed.")
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        inFlightPrepareTasks[pairKey] = task
        return await task.value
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
    @Published var activePairIdentity: String = ""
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

    func currentActiveJobSpec() -> JobSpec? {
        activeJob?.spec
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

    func cancelAll() {
        for job in queue {
            job.deadlineTask?.cancel()
            job.continuation.resume(throwing: AppleTranslationError.cancelled)
        }
        queue.removeAll()
        if let active = activeJob {
            activeJob = nil
            active.deadlineTask?.cancel()
            active.continuation.resume(throwing: AppleTranslationError.cancelled)
        }
        configuration = nil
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
            let pairID = "\(next.spec.sourceCode)->\(next.spec.targetCode)"
            if activePairIdentity == pairID, var current = configuration {
                // Reuse existing host view & TranslationSession pipeline via lightweight invalidate()
                current.invalidate()
                configuration = current
            } else {
                activePairIdentity = pairID
                configuration = TranslationSession.Configuration(source: next.source, target: next.target)
            }
            return
        }
    }
}

private struct TranslationBridgeHostView: View {
    @ObservedObject var state: TranslationBridgeState

    var body: some View {
        // Key only on language-pair identity so consecutive same-pair translations reuse the warm SwiftUI host
        Color.clear
            .id(state.activePairIdentity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .translationTask(state.configuration) { session in
                guard let spec = await MainActor.run(body: { state.currentActiveJobSpec() }) else {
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
