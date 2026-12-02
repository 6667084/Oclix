<p align="center">
  <img src="Resources/Assets/logo.png" width="128" height="128" alt="Oclix Logo" />
</p>

<h1 align="center">Oclix</h1>

<p align="center">
  <a href="README.md">简体中文</a> | <strong>English</strong>
</p>

<p align="center">
  <strong>Oculus (Visual Recognition) + Click (Finder Context Menu)</strong><br/>
  An all-in-one native macOS productivity suite unifying <b>Finder Right-Click Enhancement</b>, <b>Capture & Offline OCR (with Annotation & Pin)</b>, <b>Visual / Hover Translation</b>, and <b>One-Click Auto-Update</b>.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-0071E3?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Universal-10B981?style=flat-square&logo=apple" alt="Apple Silicon & Universal" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI-F05138?style=flat-square&logo=swift" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Language-简体中文%20%7C%20English-6366F1?style=flat-square" alt="Bilingual" />
  <img src="https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square" alt="Apache-2.0" />
</p>

---

## ✨ Highlights

- **Modular Yet Unified**: Independently toggle Right-Click, OCR, and Translation modules (enforced centrally across UI, shortcuts, Finder bridge, and URL schemes). Right-click images/PDFs in Finder to directly OCR or translate; convert OCR results to translation in one click.
- **Unified Capture Toolbar**: Draw once to OCR, translate, annotate (rectangle, vector arrow, irreversible solid privacy redaction), pin floating screenshots, copy image, or save PNG. Privacy redactions render as 100% opaque solid blocks with outward pixel alignment across all outputs (OCR, translation, pin, copy, save) and abort export on failure.
- **One-Click Auto-Update & Auto-Restart**: Check GitHub Releases directly from the menu bar, dashboard, settings, or CLI (`oclix update`). Automatically picks the matching `arm64` / `Universal` DMG, validates HTTPS redirects per hop, verifies SHA-256 + **pinned Ed25519 publisher signature (`.sig`)** + deep `codesign` & CDHash/Team ID, performs a same-volume kernel-atomic `renamex_np(RENAME_SWAP)` as the normal user (zero root elevation scripts), waits for startup health ACK, and atomically rolls back if launch fails.
- **Hardened Security & Offline-First Privacy**: Mutually authenticated `LOCAL_PEERTOKEN` + `SecCode` + CDHash FinderSync IPC (cross-restart replay & staleness protected), origin-bound macOS Keychain storage for optional API keys (rejecting embedded URL credentials/query params; never encoded into JSON settings or backups), disk-backed periodic history pruning, and CSV/Anki export sanitization.
- **Bilingual (ZH / EN) Live Switching**: Follows macOS system language by default with manual in-app switching between Simplified Chinese and English.
- **Native Apple Silicon (`arm64`) & Universal (`arm64 + x86_64`)**: Shipped as both lightweight native `arm64` DMG and full `Universal` DMG packages.

---

## 🚀 Feature Overview

### 1. Finder Right-Click Manager (Click)
- **Mutually Authenticated Sandboxed IPC**: Sandboxed `OclixFinderSync.appex` and `Oclix.app` verify each other on the same container Unix socket via XNU `LOCAL_PEERTOKEN` (`audit_token_t`), `SecCode`, canonical path, and CDHash/Team ID (fail-closed), with cross-restart replay protection, safe cold-start menu entry, and minimal menu-only snapshots (no scripts/env vars exposed).
- **Open With External Apps**: Auto-detects 25+ popular terminals, IDEs, editors, and design tools (Terminal, iTerm2, Warp, Ghostty, WezTerm, Alacritty, VS Code, Cursor, Windsurf, Trae, Zed, Xcode, JetBrains suite, Typora, Obsidian, Sublime Text, CotEditor, Photoshop, Figma, Preview, IINA) with terminal-aware parent-folder opening and quote-aware arguments.
- **New File Templates**: `.txt`, `.md`, `.json`, standards-compliant OOXML `.docx` / `.xlsx` / `.pptx`, and custom user templates (any file format) using exclusive atomic creation (`O_CREAT | O_EXCL`) and safe Finder-only auto-rename.
- **Power Actions**: Copy full paths (plain text) / file names, Direct Delete (strictly explicit item selection only, full scrollable target inspection, TOCTOU inode/device re-verification before deletion, system/home/volume roots protected), Toggle Hidden, AirDrop, Pinned Quick Folders, injection-safe Custom Shell Scripts (isolated `python3 -I` bound to `127.0.0.1` for static preview), and direct **OCR / Visual Translate** on selected images & PDFs.
- **Flexible Layout & External Volume Safety**: Configure top-level vs. `Oclix` submenu per item, choose original/monochrome/no icon styles, and work seamlessly on external drives and iCloud Drive without altering sidebar drive icons.

### 2. Capture, Annotation, Pin & Offline OCR (Oculus · OCR)
- **Frozen-Screen Multi-Display Capture**: HiDPI-aware geometric intersection mapping across mixed-DPI monitors and full-screen Spaces, excluding Oclix's own windows, with an 8x pixel magnifier and `Space` full-screen selection.
- **Irreversible Privacy Redaction & Pinned Screenshots**: Rectangle, vector arrow, 100% opaque solid privacy redaction blocks across all outputs (zero pixelated source pixels retained), undo, and aspect-ratio-safe floating pinned windows (scroll to zoom, `Option + scroll` for opacity, `ESC`/double-click to close, right-click to OCR/Translate/Save).
- **Apple Vision OCR**: Transitive row-clustered line sorting, text + multi-QR/barcode recognition (toast surfaces the primary URL + count badge; editor lists all detected URLs with a safe scheme allowlist), full multi-page PDF OCR with skipped-page reporting, clipboard image & file OCR, and drag-and-drop onto the menu bar icon.
- **Smart CJK/PDF Paragraph Formatting**: Joins hard line breaks, repairs English word hyphens, cleans spurious CJ spaces while preserving Korean inter-word spaces, and supports custom vocabulary & preferred languages.
- **Automation**: Built-in `oclix` CLI, `oclix://` URL schemes (sensitive actions such as `oclix://translate?text=...`, `clipboard-ocr`, and `selection-translate` are opt-in in General Settings), Raycast Script Commands (`Resources/Integrations/Raycast/`), and extensible `OCREngine` protocol.

### 3. Visual & Hover Translation (Oculus · Translate)
- **Three Interaction Modes**: Region screenshot translate, standalone-modifier cursor hover lookup (tracks full modifier + ordinary key release cycles; online engines wait for clean standalone release to prevent accidental chord uploads), and selection translate (authoritative `AXUIElement` extraction with zero clipboard mutation; seamlessly falls back to region translate when an app does not expose AX selection).
- **Offline-First + Optional Online/AI**: Default macOS 15 Apple Offline Translation (end-to-end deadline, job-bound session identity & one-click language pack download) + local Dictionary phonetics & POS-grouped senses; optional OpenAI-compatible (DeepSeek / GPT / Claude / Ollama), DeepL (explicitly rejects unsupported language pairs), and Google providers with boundary-preserving long-text chunking and origin-bound Keychain credentials.
- **Learning Tools**: Auto ZH ↔ EN direction detection, language-aware offline TTS pronunciation (US/UK accents), pinnable translucent cards (`ESC` to dismiss), double-click word lookup inside sentences, and Vocabulary export to **TXT / CSV (formula-safe) / Anki TSV (HTML-escaped)**.

---

## 📦 Installation & Auto-Update

> Requires **macOS 15.0 (Sequoia)** or later.

### Option 1: GitHub Releases (Recommended)

Download from [GitHub Releases](https://github.com/6667084/Oclix/releases):
- **`Oclix-<version>-arm64.dmg`** — Native Apple Silicon (M1–M4) build
- **`Oclix-<version>-universal.dmg`** — Universal binary (`arm64` + `x86_64`)

Verify checksum:
```bash
shasum -a 256 -c Oclix-1.1.0-arm64.dmg.sha256
```

If opening an ad-hoc signed community release for the first time, clear the quarantine flag once:
```bash
xattr -cr /Applications/Oclix.app
```

**Updating Later**: Click **Check for Updates…** (or **Update Available — Install & Restart**) in the menu bar, dashboard, or `Settings → Backup & About`. Oclix enforces per-hop official HTTPS + download size caps, verifies SHA-256, an Ed25519 v2 signed manifest (`.sig`, pinning both the DMG SHA-256 and exact embedded `Oclix.app` slice CDHashes), and deep `codesign`, stages onto the target volume, executes a journaled `renamex_np(RENAME_SWAP)` via the currently installed trusted CLI helper (CDHash-verified after staging; zero root elevation scripts), waits for a transaction-bound startup health ACK, terminates unhealthy candidates and rolls back atomically on failure, and cleans up genuinely interrupted journals on subsequent normal launch (optional launch checks can be disabled in General Settings).

### Option 2: Homebrew Cask (Tap)

```bash
brew tap 6667084/oclix https://github.com/6667084/Oclix.git
brew install --cask --no-quarantine 6667084/oclix/oclix
```

---

## 🛠 Building from Source

```bash
git clone https://github.com/6667084/Oclix.git
cd Oclix

swift test
bash scripts/build_app.sh --arch arm64 --version 1.1.0
bash scripts/build_app.sh --arch universal --version 1.1.0
```

---

## 🙏 Inspirations

Designed from scratch with clean-room Swift 6 code, inspired by the workflows of [wflixu/RClick](https://github.com/wflixu/RClick), [amebalabs/TRex](https://github.com/amebalabs/TRex), and [yelog/SnapTraTranslator](https://github.com/yelog/SnapTraTranslator).

## 📄 License

Licensed under the [Apache License 2.0](LICENSE).
