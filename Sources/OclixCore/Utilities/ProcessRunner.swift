import Darwin
import Foundation

public enum ProcessRunnerError: LocalizedError, Sendable {
    case timedOut(executable: String, seconds: Double)

    public var errorDescription: String? {
        switch self {
        case .timedOut(let exec, let secs):
            return "Subprocess '\(exec)' timed out after \(String(format: "%.1f", secs))s."
        }
    }
}

public struct ProcessRunResult: Sendable, Equatable {
    public let terminationStatus: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutString: String {
        (String(data: stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var stderrString: String {
        (String(data: stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Deadlock-free subprocess runner that drains stdout and stderr concurrently with a bounded memory cap
/// and strict wall-clock timeout before waiting for exit.
public enum ProcessRunner {
    private final class BoundedBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int
        private var data = Data()

        init(maxBytes: Int) {
            self.maxBytes = maxBytes
        }

        func append(_ chunk: Data) {
            lock.lock()
            if data.count < maxBytes {
                let remaining = maxBytes - data.count
                data.append(chunk.prefix(remaining))
            }
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    public static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        timeoutSeconds: Double = 30.0,
        maxOutputBytes: Int = 262_144
    ) throws -> ProcessRunResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let env = environment {
            proc.environment = env
        }
        if let cwd = currentDirectoryURL {
            proc.currentDirectoryURL = cwd
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let outBuf = BoundedBuffer(maxBytes: maxOutputBytes)
        let errBuf = BoundedBuffer(maxBytes: maxOutputBytes)
        let group = DispatchGroup()

        func drain(_ handle: FileHandle, into target: BoundedBuffer) {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    target.append(chunk)
                }
            }
        }

        // Install terminationHandler BEFORE proc.run() so ultra-fast exits can never miss the semaphore signal
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSem.signal()
        }

        try proc.run()

        // Close parent's write-side pipe descriptors immediately so EOF is observed promptly on child exit
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        drain(outPipe.fileHandleForReading, into: outBuf)
        drain(errPipe.fileHandleForReading, into: errBuf)

        let waitResult = exitSem.wait(timeout: .now() + max(0.1, timeoutSeconds))
        if waitResult == .timedOut {
            proc.terminate()
            if exitSem.wait(timeout: .now() + 1.0) == .timedOut {
                _ = Darwin.kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 1.0)
            }
            _ = group.wait(timeout: .now() + 1.0)
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            throw ProcessRunnerError.timedOut(executable: executablePath, seconds: timeoutSeconds)
        }

        _ = group.wait(timeout: .now() + 2.0)
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()

        return ProcessRunResult(
            terminationStatus: proc.terminationStatus,
            stdout: outBuf.snapshot(),
            stderr: errBuf.snapshot()
        )
    }
}
