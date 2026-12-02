#!/usr/bin/env bash
set -euo pipefail

# Oclix Unified macOS Bundle & DMG Builder
# Supports: --arch arm64 | x86_64 | universal
#           --version 1.0.0
#           --sign-identity "-" (default ad-hoc, or Developer ID Application: ...)
#           --skip-dmg

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="arm64"
VERSION="1.0.0"
SIGN_IDENTITY="${OCLIX_SIGN_IDENTITY:--}"
SKIP_DMG="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --sign-identity) SIGN_IDENTITY="$2"; shift 2 ;;
    --skip-dmg) SKIP_DMG="true"; shift ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

case "$ARCH" in
  arm64|x86_64|universal) ;;
  *) echo "Unsupported --arch '$ARCH'. Use arm64, x86_64, or universal."; exit 1 ;;
esac

echo "==> Building Oclix v${VERSION} (${ARCH})..."
cd "$ROOT_DIR"

# Ensure icon and templates exist
if [[ ! -f "Resources/Assets/AppIcon.icns" ]]; then
  echo "==> Generating AppIcon.icns..."
  swift scripts/generate_icon.swift
fi
if [[ ! -f "Resources/Templates/blank.docx" ]]; then
  echo "==> Generating Office document templates..."
  python3 scripts/generate_templates.py
fi

DIST_DIR="$ROOT_DIR/dist"
STAGE_DIR="$DIST_DIR/stage-${ARCH}"
APP_BUNDLE="$STAGE_DIR/Oclix.app"
APPEX_BUNDLE="$APP_BUNDLE/Contents/PlugIns/OclixFinderSync.appex"
rm -rf "$STAGE_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS/cli" \
         "$APP_BUNDLE/Contents/Resources/Templates" \
         "$APPEX_BUNDLE/Contents/MacOS"

SDK_PATH="$(xcrun --show-sdk-path)"
CORE_SOURCES=($(find Sources/OclixCore -name '*.swift' | sort))
EXT_SOURCES=($(find Sources/OclixFinderSync -name '*.swift' | sort))

build_single_arch() {
  local target_arch="$1"
  echo "==> Compiling SwiftPM products (Oclix & oclix) for ${target_arch}..."
  swift build -c release --arch "$target_arch"

  local bin_dir
  bin_dir="$(swift build -c release --arch "$target_arch" --show-bin-path)"
  local ext_out="$STAGE_DIR/OclixFinderSync-${target_arch}"
  local core_mod_dir="$STAGE_DIR/core-mod-${target_arch}"
  mkdir -p "$core_mod_dir"

  echo "==> Compiling OclixCore (extension-safe) + OclixFinderSync.appex for ${target_arch}..."
  swiftc -O -sdk "$SDK_PATH" \
    -target "${target_arch}-apple-macosx15.0" \
    -swift-version 6 \
    -application-extension \
    -emit-module -emit-library \
    -module-name OclixCore \
    -emit-module-path "$core_mod_dir/OclixCore.swiftmodule" \
    -o "$core_mod_dir/libOclixCore.a" \
    -static \
    "${CORE_SOURCES[@]}"

  swiftc -O -sdk "$SDK_PATH" \
    -target "${target_arch}-apple-macosx15.0" \
    -swift-version 6 \
    -application-extension \
    -parse-as-library \
    -I "$core_mod_dir" \
    -L "$core_mod_dir" \
    -lOclixCore \
    -framework AppKit \
    -framework FinderSync \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$ext_out" \
    "${EXT_SOURCES[@]}"

  echo "$bin_dir" > "$STAGE_DIR/bindir-${target_arch}.txt"
}

if [[ "$ARCH" == "universal" ]]; then
  build_single_arch "arm64"
  build_single_arch "x86_64"

  ARM_BIN="$(cat "$STAGE_DIR/bindir-arm64.txt")"
  X64_BIN="$(cat "$STAGE_DIR/bindir-x86_64.txt")"

  echo "==> Combining arm64 + x86_64 binaries via lipo..."
  lipo -create "$ARM_BIN/Oclix" "$X64_BIN/Oclix" -output "$APP_BUNDLE/Contents/MacOS/Oclix"
  lipo -create "$ARM_BIN/oclix-cli" "$X64_BIN/oclix-cli" -output "$APP_BUNDLE/Contents/MacOS/cli/oclix"
  lipo -create "$STAGE_DIR/OclixFinderSync-arm64" "$STAGE_DIR/OclixFinderSync-x86_64" -output "$APPEX_BUNDLE/Contents/MacOS/OclixFinderSync"
else
  build_single_arch "$ARCH"
  BIN_DIR="$(cat "$STAGE_DIR/bindir-${ARCH}.txt")"
  cp "$BIN_DIR/Oclix" "$APP_BUNDLE/Contents/MacOS/Oclix"
  cp "$BIN_DIR/oclix-cli" "$APP_BUNDLE/Contents/MacOS/cli/oclix"
  cp "$STAGE_DIR/OclixFinderSync-${ARCH}" "$APPEX_BUNDLE/Contents/MacOS/OclixFinderSync"
fi

chmod +x "$APP_BUNDLE/Contents/MacOS/Oclix" \
         "$APP_BUNDLE/Contents/MacOS/cli/oclix" \
         "$APPEX_BUNDLE/Contents/MacOS/OclixFinderSync"

# Copy plists, icon, and templates
cp Resources/Info.plist "$APP_BUNDLE/Contents/Info.plist"
cp Resources/FinderSync-Info.plist "$APPEX_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$APPEX_BUNDLE/Contents/Info.plist"
cp Resources/Assets/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R Resources/Templates/. "$APP_BUNDLE/Contents/Resources/Templates/"

# Codesign (inner components first, then outer app bundle)
echo "==> Signing bundle with identity '${SIGN_IDENTITY}'..."
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi

codesign "${SIGN_FLAGS[@]}" --entitlements Resources/FinderSync.entitlements "$APPEX_BUNDLE"
codesign "${SIGN_FLAGS[@]}" "$APP_BUNDLE/Contents/MacOS/cli/oclix"
codesign "${SIGN_FLAGS[@]}" --entitlements Resources/Oclix.entitlements "$APP_BUNDLE"

echo "==> Verifying binary architectures..."
file "$APP_BUNDLE/Contents/MacOS/Oclix"
file "$APP_BUNDLE/Contents/MacOS/cli/oclix"
file "$APPEX_BUNDLE/Contents/MacOS/OclixFinderSync"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "$SKIP_DMG" == "false" ]]; then
  DMG_STAGE="$STAGE_DIR/dmg-root"
  DMG_NAME="Oclix-${VERSION}-${ARCH}.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  rm -rf "$DMG_STAGE" "$DMG_PATH"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"

  echo "==> Creating DMG: $DMG_PATH"
  hdiutil create -volname "Oclix ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov -format UDZO \
    "$DMG_PATH"

  shasum -a 256 "$DMG_PATH" | tee "${DMG_PATH}.sha256"
  echo "==> Built: $DMG_PATH"
else
  echo "==> Built App Bundle: $APP_BUNDLE"
fi
