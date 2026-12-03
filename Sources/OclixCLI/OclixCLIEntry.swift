import AppKit
import Foundation
import ImageIO
import OclixCore
import Vision

enum CLIError: LocalizedError {
    case usage(String)
    case fileLoadFailed(String)
    case noClipboardImage
    case schemeOpenFailed(String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .fileLoadFailed(let path): return "Cannot read image: \(path) (only image files are supported)"
        case .noClipboardImage: return "Clipboard does not contain an image."
        case .schemeOpenFailed(let url): return "Failed to open Oclix URL scheme: \(url)"
        }
    }
}

@main
struct OclixCLIMain {
    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif"
    ]

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printHelp()
            return
        }

        do {
            switch command {
            case "-h", "--help", "help":
                printHelp()
            case "-v", "--version", "version":
                print("oclix \(OclixVersion.current) (\(currentArch()))")
            case "ocr":
                try runOCR(Array(args.dropFirst()))
            case "clipboard":
                try runClipboardOCR(Array(args.dropFirst()))
            case "capture":
                try openScheme("oclix://capture")
            case "translate":
                let rest = Array(args.dropFirst())
                if !rest.isEmpty {
                    let query = rest.joined(separator: " ")
                    var components = URLComponents()
                    components.scheme = "oclix"
                    components.host = "translate"
                    components.queryItems = [URLQueryItem(name: "text", value: query)]
                    guard let url = components.url else {
                        throw CLIError.usage("Unable to encode translate query.")
                    }
                    try openURL(url)
                } else {
                    try openScheme("oclix://translate")
                }
            case "settings":
                try openScheme("oclix://settings")
            case "history":
                try openScheme("oclix://history")
            case "vocabulary", "vocab":
                try openScheme("oclix://vocabulary")
            case "hover-toggle":
                try openScheme("oclix://hover-toggle")
            case "update":
                try openScheme("oclix://check-update")
            case "doctor":
                runDoctor()
            case "_apply-update":
                try runInternalAtomicUpdate(Array(args.dropFirst()))
            default:
                fputs("Unknown command: \(command)\n", stderr)
                printHelp()
                exit(1)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func printHelp() {
        print("""
        Oclix CLI (v\(OclixVersion.current)) - macOS OCR, Visual Translation & Right-Click Automation

        USAGE:
          oclix ocr <image> [--smart|--preserve|--single] [--lang zh-Hans,en-US] [--copy]
          oclix clipboard [--smart|--preserve|--single] [--lang zh-Hans,en-US] [--copy]
          oclix capture                 Trigger Oclix unified screen capture toolbar
          oclix translate [text...]     Trigger screen translation (or translate given text)
          oclix hover-toggle            Toggle cursor hover instant translation
          oclix settings                Open Oclix Settings window
          oclix history                 Open Oclix History dashboard
          oclix vocabulary              Open Oclix Vocabulary dashboard
          oclix update                  Check for Oclix updates (one-click update & restart)
          oclix doctor                  Inspect local architecture, config, extension & permissions
          oclix --version               Show CLI version and CPU architecture
        """)
    }

    private static func runOCR(_ args: [String]) throws {
        let userOCR = SharedConfigStore().loadSettings().ocr
        var filePath: String?
        var mode: TextFormattingMode = userOCR.formattingMode
        var languages = userOCR.preferredLanguages.isEmpty
            ? ["zh-Hans", "en-US", "zh-Hant", "ja-JP"]
            : userOCR.preferredLanguages
        var copyToClipboard = false
        var parsingOptions = true

        var i = 0
        while i < args.count {
            let a = args[i]
            if parsingOptions && a == "--" {
                parsingOptions = false
                i += 1
                continue
            }
            if parsingOptions && a.hasPrefix("-") {
                switch a {
                case "--smart": mode = .smartParagraph
                case "--preserve", "--raw": mode = .preserveLines
                case "--single": mode = .singleLine
                case "--copy": copyToClipboard = true
                case "--lang":
                    guard i + 1 < args.count else {
                        throw CLIError.usage("Missing value for --lang (example: --lang zh-Hans,en-US)")
                    }
                    let parsed = args[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    guard !parsed.isEmpty else {
                        throw CLIError.usage("--lang must specify at least one language code.")
                    }
                    languages = parsed
                    i += 1
                default:
                    throw CLIError.usage("Unknown option '\(a)'. Use '--' before paths starting with '-'.")
                }
            } else {
                if filePath == nil {
                    filePath = a
                } else {
                    throw CLIError.usage("Unexpected extra argument: \(a)")
                }
            }
            i += 1
        }

        guard let path = filePath else {
            throw CLIError.usage("Usage: oclix ocr <image> [--smart|--preserve|--single] [--lang zh-Hans,en-US] [--copy]")
        }

        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard supportedImageExtensions.contains(url.pathExtension.lowercased()) else {
            throw CLIError.fileLoadFailed(url.path)
        }
        let cgImage: CGImage
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            cgImage = cg
        } else if let img = NSImage(contentsOf: url),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cgImage = cg
        } else {
            throw CLIError.fileLoadFailed(url.path)
        }
        let rawText = try recognizeCGImage(
            cgImage,
            languages: languages,
            customWords: userOCR.customWords,
            detectBarcodes: userOCR.detectBarcodesAndQR
        )

        let formatted = TextFormatting.format(
            rawText,
            mode: mode,
            normalizeCJKSpacing: userOCR.normalizeCJKSpacing
        )
        print(formatted)
        if copyToClipboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(formatted, forType: .string)
        }
    }

    private static func runClipboardOCR(_ args: [String]) throws {
        let userOCR = SharedConfigStore().loadSettings().ocr
        var mode: TextFormattingMode = userOCR.formattingMode
        var languages = userOCR.preferredLanguages.isEmpty
            ? ["zh-Hans", "en-US"]
            : userOCR.preferredLanguages
        var copyToClipboard = false

        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--smart": mode = .smartParagraph
            case "--preserve", "--raw": mode = .preserveLines
            case "--single": mode = .singleLine
            case "--copy": copyToClipboard = true
            case "--lang":
                guard i + 1 < args.count else {
                    throw CLIError.usage("Missing value for --lang (example: --lang zh-Hans,en-US)")
                }
                let parsed = args[i + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !parsed.isEmpty else {
                    throw CLIError.usage("--lang must specify at least one language code.")
                }
                languages = parsed
                i += 1
            default:
                throw CLIError.usage("Unknown option '\(a)' for clipboard command.")
            }
            i += 1
        }

        let pb = NSPasteboard.general
        let availableTypes = Set(pb.types ?? [])
        let cgImage: CGImage?
        if availableTypes.contains(.fileURL),
           let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let imageFiles = fileURLs.filter { url in
                guard supportedImageExtensions.contains(url.pathExtension.lowercased()) else { return false }
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            if let firstImage = imageFiles.first {
                if let source = CGImageSourceCreateWithURL(firstImage as CFURL, nil),
                   let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
                   cg.width >= 3, cg.height >= 3 {
                    cgImage = cg
                } else {
                    cgImage = nil
                }
            } else {
                // Only non-image files in pasteboard; do NOT OCR Finder file icon TIFF
                cgImage = nil
            }
        } else {
            let imageTypes: [NSPasteboard.PasteboardType] = [
                .png,
                NSPasteboard.PasteboardType("public.jpeg"),
                NSPasteboard.PasteboardType("public.heic"),
                NSPasteboard.PasteboardType("org.webmproject.webp"),
                .tiff,
                NSPasteboard.PasteboardType("com.compuserve.gif"),
                NSPasteboard.PasteboardType("com.microsoft.bmp")
            ]
            var decoded: CGImage? = nil
            for type in imageTypes where availableTypes.contains(type) {
                guard let data = pb.data(forType: type), !data.isEmpty else { continue }
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
                if let uti = CGImageSourceGetType(source) as String? {
                    let lower = uti.lowercased()
                    if lower.contains("pdf") || lower.contains("postscript") { continue }
                }
                if let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
                   cg.width >= 3, cg.height >= 3 {
                    decoded = cg
                    break
                }
            }
            cgImage = decoded
        }

        guard let cg = cgImage else {
            throw CLIError.noClipboardImage
        }
        let raw = try recognizeCGImage(
            cg,
            languages: languages,
            customWords: userOCR.customWords,
            detectBarcodes: userOCR.detectBarcodesAndQR
        )
        let formatted = TextFormatting.format(
            raw,
            mode: mode,
            normalizeCJKSpacing: userOCR.normalizeCJKSpacing
        )
        print(formatted)
        if copyToClipboard {
            pb.clearContents()
            pb.setString(formatted, forType: .string)
        }
    }

    private static func recognizeCGImage(
        _ image: CGImage,
        languages: [String],
        customWords: [String],
        detectBarcodes: Bool
    ) throws -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        req.recognitionLanguages = languages
        if !customWords.isEmpty {
            req.customWords = customWords
        }

        var requests: [VNRequest] = [req]
        let qrReq = VNDetectBarcodesRequest()
        if detectBarcodes {
            requests.append(qrReq)
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform(requests)

        let items: [OCRBoxItem<VNRecognizedTextObservation>] = (req.results ?? []).map { obs in
            OCRBoxItem(
                minX: Double(obs.boundingBox.minX),
                maxX: Double(obs.boundingBox.maxX),
                minY: Double(obs.boundingBox.minY),
                maxY: Double(obs.boundingBox.maxY),
                payload: obs
            )
        }
        let lines = OCRObservationSorter.sort(items)
            .compactMap { $0.payload.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let qrPayloads = detectBarcodes
            ? (qrReq.results ?? []).compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            : []

        if !lines.isEmpty {
            let text = lines.joined(separator: "\n")
            let extraQR = qrPayloads.filter { !text.contains($0) }
            return extraQR.isEmpty ? text : (text + "\n\n" + extraQR.joined(separator: "\n"))
        }
        return qrPayloads.joined(separator: "\n")
    }

    private static func openScheme(_ urlString: String) throws {
        guard let url = URL(string: urlString) else {
            throw CLIError.schemeOpenFailed(urlString)
        }
        try openURL(url)
    }

    private static func openURL(_ url: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = [url.absoluteString]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw CLIError.schemeOpenFailed(url.absoluteString)
        }
    }

    private static func runDoctor() {
        let store = SharedConfigStore()
        let settings = store.loadSettings()
        let sockPath = OclixIPC.defaultSocketPath()
        let sockCheck = OclixIPC.validateSocketPathLength(sockPath)
        print("Oclix Environment Doctor (v\(OclixVersion.current))")
        print("  Architecture      : \(currentArch())")
        print("  macOS Version     : \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("  Config Directory  : \(store.baseDirectory.path)")
        print("  IPC Socket Path   : \(sockPath) (\(sockCheck.byteCount)/\(OclixIPC.maxUnixSocketPathBytes) bytes — \(sockCheck.valid ? "OK" : "TOO LONG"))")
        print("  Language Setting  : \(settings.language.rawValue) (resolved: \(L10n.resolvedCode(for: settings.language)))")
        print("  Modules Enabled   : RightClick=\(settings.enableRightClickModule), OCR=\(settings.enableOCRModule), Translation=\(settings.enableTranslationModule)")
        print("  Screen Recording  : \(CGPreflightScreenCaptureAccess() ? "Granted" : "Not Granted")")
        print("  Accessibility     : \(AXIsProcessTrusted() ? "Granted" : "Not Granted")")

        if let res = try? ProcessRunner.run(
            executablePath: "/usr/bin/pluginkit",
            arguments: ["-m", "-D", "-v", "-i", OclixIPC.finderExtensionBundleIdentifier],
            timeoutSeconds: 6
        ), res.terminationStatus == 0 {
            let regs = AtomicBundleUpdater.parsePluginkitRegistrations(
                res.stdoutString,
                bundleID: OclixIPC.finderExtensionBundleIdentifier
            )
            if regs.isEmpty {
                print("  Finder Extension  : Not registered")
            } else {
                for (i, reg) in regs.enumerated() {
                    let prefix = i == 0 ? "  Finder Extension  : " : "                      "
                    print("\(prefix)[\(reg.isEnabled ? "ENABLED" : "DISABLED")] \(reg.path)")
                }
            }
        }
    }

    private static func currentArch() -> String {
        OclixVersion.currentArchitectureDisplayName
    }

    private static func runInternalAtomicUpdate(_ args: [String]) throws {
        guard args.count >= 8 else {
            throw CLIError.usage("Usage: oclix _apply-update <txID> <oldPID> <stagedApp> <targetApp> <stagingRoot> <expectedVersion> <reEnableExt:0|1> <commaCDHashes> [teamID]")
        }
        let txID = args[0]
        let oldPID = Int32(args[1]) ?? 0
        let stagedApp = args[2]
        let targetApp = args[3]
        let stagingRoot = args[4]
        let expectedVersion = args[5]
        let reEnableExt = args[6] == "1"
        let expectedCDHashes = args[7].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let expectedTeamID = args.count > 8 && !args[8].isEmpty ? args[8] : nil

        guard !txID.isEmpty, !expectedCDHashes.isEmpty else {
            throw CLIError.usage("Transaction ID and publisher-signed CDHashes are mandatory (fail-closed).")
        }

        let outcome = AtomicBundleUpdater.applyStagedUpdate(
            transactionID: txID,
            oldPID: oldPID,
            stagedAppPath: stagedApp,
            targetAppPath: targetApp,
            stagingRootPath: stagingRoot,
            expectedVersion: expectedVersion,
            reEnableFinderExtension: reEnableExt,
            expectedCDHashes: expectedCDHashes,
            expectedTeamID: expectedTeamID
        )
        if !outcome.succeeded {
            fputs("Update apply failed (rolledBack=\(outcome.rolledBack)): \(outcome.message)\n", stderr)
            exit(1)
        }
    }
}
