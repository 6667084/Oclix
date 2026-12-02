import AppKit
import Foundation
import OclixCore
import PDFKit
import Vision

enum CLIError: LocalizedError {
    case usage(String)
    case fileLoadFailed(String)
    case noClipboardImage

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .fileLoadFailed(let path): return "Cannot read image or PDF: \(path)"
        case .noClipboardImage: return "Clipboard does not contain an image."
        }
    }
}

@main
struct OclixCLIMain {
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
                print("oclix 1.0.0 (\(currentArch()))")
            case "ocr":
                try runOCR(Array(args.dropFirst()))
            case "clipboard":
                try runClipboardOCR(Array(args.dropFirst()))
            case "capture":
                openScheme("oclix://capture")
            case "translate":
                if let text = args.dropFirst().first {
                    let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    openScheme("oclix://translate?text=\(encoded)")
                } else {
                    openScheme("oclix://translate")
                }
            case "settings":
                openScheme("oclix://settings")
            case "history":
                openScheme("oclix://history")
            case "hover-toggle":
                openScheme("oclix://hover-toggle")
            case "doctor":
                runDoctor()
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
        Oclix CLI (v1.0.0) - macOS OCR, Visual Translation & Right-Click Automation

        USAGE:
          oclix ocr <image-or-pdf> [--smart|--preserve|--single] [--lang zh-Hans,en-US] [--copy]
          oclix clipboard [--smart|--preserve|--single] [--copy]
          oclix capture                 Trigger Oclix unified screen capture toolbar
          oclix translate [text]        Trigger screen translation (or translate given text)
          oclix hover-toggle            Toggle cursor hover instant translation
          oclix settings                Open Oclix Settings window
          oclix history                 Open Oclix History & Vocabulary dashboard
          oclix doctor                  Inspect local architecture, config & FinderSync status
          oclix --version               Show CLI version and CPU architecture
        """)
    }

    private static func runOCR(_ args: [String]) throws {
        var filePath: String?
        var mode: TextFormattingMode = .smartParagraph
        var languages = ["zh-Hans", "en-US", "zh-Hant", "ja-JP"]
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
                if i + 1 < args.count {
                    languages = args[i + 1].split(separator: ",").map(String.init)
                    i += 1
                }
            default:
                if filePath == nil { filePath = a }
            }
            i += 1
        }

        guard let path = filePath else {
            throw CLIError.usage("Usage: oclix ocr <image-or-pdf> [--smart|--preserve|--single] [--copy]")
        }

        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let rawText: String
        if url.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: url) else {
                throw CLIError.fileLoadFailed(url.path)
            }
            var chunks: [String] = []
            for p in 0..<pdf.pageCount {
                guard let page = pdf.page(at: p) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let thumb = page.thumbnail(of: CGSize(width: bounds.width * 2, height: bounds.height * 2), for: .mediaBox)
                if let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let text = try recognizeCGImage(cg, languages: languages)
                    if !text.isEmpty { chunks.append(text) }
                }
            }
            rawText = chunks.joined(separator: "\n\n")
        } else {
            guard let img = NSImage(contentsOf: url),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw CLIError.fileLoadFailed(url.path)
            }
            rawText = try recognizeCGImage(cg, languages: languages)
        }

        let formatted = TextFormatting.format(rawText, mode: mode, normalizeCJKSpacing: true)
        print(formatted)
        if copyToClipboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(formatted, forType: .string)
        }
    }

    private static func runClipboardOCR(_ args: [String]) throws {
        let mode: TextFormattingMode = args.contains("--preserve") ? .preserveLines : (args.contains("--single") ? .singleLine : .smartParagraph)
        let copyToClipboard = args.contains("--copy")

        let pb = NSPasteboard.general
        guard let nsImage = NSImage(pasteboard: pb),
              let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw CLIError.noClipboardImage
        }
        let raw = try recognizeCGImage(cg, languages: ["zh-Hans", "en-US"])
        let formatted = TextFormatting.format(raw, mode: mode, normalizeCJKSpacing: true)
        print(formatted)
        if copyToClipboard {
            pb.clearContents()
            pb.setString(formatted, forType: .string)
        }
    }

    private static func recognizeCGImage(_ image: CGImage, languages: [String]) throws -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        req.recognitionLanguages = languages

        let qrReq = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([req, qrReq])

        let lines = (req.results ?? [])
            .sorted { a, b in
                if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.015 {
                    return a.boundingBox.midY > b.boundingBox.midY
                }
                return a.boundingBox.minX < b.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string }

        if !lines.isEmpty {
            return lines.joined(separator: "\n")
        }
        let qrPayloads = (qrReq.results ?? []).compactMap(\.payloadStringValue)
        return qrPayloads.joined(separator: "\n")
    }

    private static func openScheme(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    private static func runDoctor() {
        let store = SharedConfigStore()
        let settings = store.loadSettings()
        print("Oclix Environment Doctor")
        print("  Architecture      : \(currentArch())")
        print("  macOS Version     : \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("  Config Directory  : \(store.baseDirectory.path)")
        print("  Language Setting  : \(settings.language.rawValue) (resolved: \(L10n.resolvedCode(for: settings.language)))")
        print("  Modules Enabled   : RightClick=\(settings.enableRightClickModule), OCR=\(settings.enableOCRModule), Translation=\(settings.enableTranslationModule)")
        print("  Screen Recording  : \(CGPreflightScreenCaptureAccess() ? "Granted" : "Not Granted")")
        print("  Accessibility     : \(AXIsProcessTrusted() ? "Granted" : "Not Granted")")
    }

    private static func currentArch() -> String {
        #if arch(arm64)
        return "arm64 (Apple Silicon Native)"
        #elseif arch(x86_64)
        return "x86_64 (Intel)"
        #else
        return "unknown"
        #endif
    }
}
