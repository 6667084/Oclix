<p align="center">
  <img src="Resources/Assets/logo.png" width="128" height="128" alt="Oclix Logo" />
</p>

<h1 align="center">Oclix</h1>

<p align="center">
  <a href="README.md">简体中文</a> | <strong>English</strong>
</p>

<p align="center">
  <strong>Oculus (Visual Recognition) + Click (Finder Context Menu)</strong><br/>
  An all-in-one native macOS productivity suite unifying <b>Finder Right-Click Enhancement</b>, <b>Capture & Offline OCR (with Annotation & Pin)</b>, and <b>Visual / Hover Translation</b>.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-0071E3?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Universal-10B981?style=flat-square" alt="Apple Silicon & Universal" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI-F05138?style=flat-square&logo=swift" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Language-简体中文%20%7C%20English-6366F1?style=flat-square" alt="Bilingual" />
  <img src="https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square" alt="Apache-2.0" />
</p>

---

## ✨ Highlights

- **Modular Yet Unified**: Independently toggle Right-Click, OCR, and Translation modules—while bridging them seamlessly (right-click images/PDFs in Finder to directly OCR or translate; convert OCR results to translation in one click).
- **Unified Capture Toolbar**: Draw once to OCR, translate, annotate (rectangle, arrow, pixel mosaic), pin floating screenshots, copy image, or save PNG.
- **Offline-First & Private**: Powered by Apple Vision, ScreenCaptureKit, macOS 15 Apple Translation, built-in Dictionary Services, and AVFoundation TTS—zero telemetry and optional BYOK online/AI translation providers.
- **Bilingual (ZH / EN) Live Switching**: Follows macOS system language by default with manual in-app switching between Simplified Chinese and English.
- **Native Apple Silicon (`arm64`) & Universal (`arm64 + x86_64`)**: Shipped as both lightweight native `arm64` DMG and full `Universal` DMG packages.

---

## 🚀 Feature Overview

### 1. Finder Right-Click Manager (Click)
- **Open With External Apps**: Auto-detects 25+ popular terminals, IDEs, editors, and design tools (Terminal, iTerm2, Warp, Ghostty, WezTerm, Alacritty, VS Code, Cursor, Windsurf, Trae, Zed, Xcode, JetBrains suite, Typora, Obsidian, Sublime Text, CotEditor, Photoshop, Figma, Preview, IINA) with terminal-aware parent-folder opening, custom arguments, and environment variables.
- **New File Templates**: `.txt`, `.md`, `.json`, valid OOXML `.docx` / `.xlsx` / `.pptx`, iWork templates, and custom templates with automatic Finder rename.
- **Power Actions**: Copy full paths / file names, Direct Delete (bypass Trash with confirmation, hold `Option` to skip), Toggle Hidden, AirDrop, Pinned Quick Folders, Custom Shell Scripts (`$OCLIX_DIR`, `$OCLIX_TARGETS`), and direct **OCR / Visual Translate** on selected images & PDFs.
- **Flexible Layout & External Volume Safety**: Configure top-level vs. `Oclix` submenu per item, choose original/monochrome/no icon styles, and work seamlessly on external drives and iCloud Drive without altering sidebar drive icons.

### 2. Capture, Annotation, Pin & Offline OCR (Oculus · OCR)
- **Frozen-Screen Multi-Display Capture**: HiDPI-aware coordinate mapping across mixed-DPI monitors and full-screen Spaces, complete with an 8x pixel magnifier and `Space` full-screen selection.
- **Lightweight Annotation & Pinned Screenshots**: Rectangle, vector arrow, CoreImage pixel mosaic, undo, and floating resizable/translucent pinned windows with right-click OCR/Translate.
- **Apple Vision OCR**: Text, QR codes & barcodes (one-click URL open), multi-page PDF OCR, clipboard image OCR, and drag-and-drop onto the menu bar icon.
- **Smart CJK/PDF Paragraph Formatting**: Joins hard line breaks, repairs English word hyphens, cleans spurious CJK spaces, and supports custom vocabulary lists.
- **Automation**: Built-in `oclix` CLI, `oclix://` URL schemes, Raycast Script Commands (`Resources/Integrations/Raycast/`), and extensible `OCREngine` protocol.

### 3. Visual & Hover Translation (Oculus · Translate)
- **Three Interaction Modes**: Region screenshot translate, single-modifier cursor hover lookup (hold continuous / single tap / short-press sticky), and selection translate (AXUIElement + safe clipboard fallback).
- **Offline-First + Optional Online/AI**: Default macOS 15 Apple Offline Translation + local Dictionary phonetics & POS-grouped senses; optional OpenAI-compatible (DeepSeek / GPT / Claude / Ollama), DeepL, and Google providers.
- **Learning Tools**: Auto ZH ↔ EN direction detection, offline TTS pronunciation (US/UK accents), pinnable translucent cards, double-click word lookup inside sentences, and Vocabulary export to **TXT / CSV / Anki TSV**.

---

## 📦 Installation

> Requires **macOS 15.0 (Sequoia)** or later.

Download from [GitHub Releases](https://github.com/6667084/Oclix/releases):
- **`Oclix-<version>-arm64.dmg`** — Native Apple Silicon (M1–M4) build
- **`Oclix-<version>-universal.dmg`** — Universal binary (`arm64` + `x86_64`)

If opening an ad-hoc signed community release for the first time, clear the quarantine flag once:

```bash
xattr -cr /Applications/Oclix.app
```

---

## 🛠 Building from Source

```bash
git clone https://github.com/6667084/Oclix.git
cd Oclix

swift test
bash scripts/build_app.sh --arch arm64 --version 1.0.0
bash scripts/build_app.sh --arch universal --version 1.0.0
```

---

## 🙏 Inspirations

Designed from scratch with clean-room Swift 6 code, inspired by the workflows of [wflixu/RClick](https://github.com/wflixu/RClick), [amebalabs/TRex](https://github.com/amebalabs/TRex), and [yelog/SnapTraTranslator](https://github.com/yelog/SnapTraTranslator).

## 📄 License

Licensed under the [Apache License 2.0](LICENSE).
