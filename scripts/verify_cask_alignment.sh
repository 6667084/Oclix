#!/usr/bin/env bash
set -euo pipefail

# Strict release gate: verifies ALL 6 exact named release assets exist in <dist-dir>,
# recomputes SHA-256 directly from both DMGs, strictly validates .sha256 filename & hash format,
# verifies Ed25519 v2 manifests, mounts both DMGs read-only to assert Bundle ID, version, and
# required CPU slices across Oclix, cli/oclix, and OclixFinderSync, and verifies Casks/oclix.rb alignment.
# Usage: bash scripts/verify_cask_alignment.sh <version> <dist-dir>

VERSION="${1:?Usage: verify_cask_alignment.sh <version> <dist-dir>}"
DIST_DIR="${2:?Usage: verify_cask_alignment.sh <version> <dist-dir>}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CASK_FILE="$ROOT_DIR/Casks/oclix.rb"

ARM_DMG="$DIST_DIR/Oclix-${VERSION}-arm64.dmg"
UNI_DMG="$DIST_DIR/Oclix-${VERSION}-universal.dmg"

for f in \
  "$ARM_DMG" "${ARM_DMG}.sha256" "${ARM_DMG}.sig" \
  "$UNI_DMG" "${UNI_DMG}.sha256" "${UNI_DMG}.sig"; do
  if [[ ! -f "$f" ]]; then
    echo "Missing required release asset: $f" >&2
    exit 1
  fi
done

# 1. Recompute actual SHA-256 directly from final DMG bytes and strictly validate each .sha256 file
#    (must contain EXACTLY 1 non-empty line with the exact recomputed hash and canonical DMG basename)
verify_sha256_file() {
  local dmg_path="$1"
  local expected_name="$2"
  local sha_file="${dmg_path}.sha256"
  local actual_sha
  actual_sha="$(shasum -a 256 "$dmg_path" | awk '{print $1}')"

  ruby - "$sha_file" "$actual_sha" "$expected_name" <<'RUBY' || return 1
sha_file, actual_sha, expected_name = ARGV
lines = File.readlines(sha_file, chomp: true).reject(&:empty?)
abort "#{sha_file} must contain exactly 1 checksum line (found #{lines.size})" unless lines.size == 1
line = lines[0]
pattern = /\A([0-9a-f]{64})[ \t]+\*?#{Regexp.escape(expected_name)}\z/
m = pattern.match(line)
abort "#{sha_file} format/filename mismatch: got #{line.inspect}, expected '#{actual_sha}  #{expected_name}'" unless m
abort "#{sha_file} hash mismatch: got #{m[1]}, recomputed #{actual_sha}" unless m[1] == actual_sha
RUBY

  printf '%s' "$actual_sha"
}

ARM_SHA="$(verify_sha256_file "$ARM_DMG" "Oclix-${VERSION}-arm64.dmg")" || exit 1
UNI_SHA="$(verify_sha256_file "$UNI_DMG" "Oclix-${VERSION}-universal.dmg")" || exit 1

# 2. Verify Ed25519 v2 publisher manifests, embedded Oclix.app deep codesign & all slice CDHashes
swift "$ROOT_DIR/scripts/sign_release_asset.swift" --verify "$ARM_DMG" "$VERSION"
swift "$ROOT_DIR/scripts/sign_release_asset.swift" --verify "$UNI_DMG" "$VERSION"

# 3. Mount both DMGs read-only and verify Bundle ID, version, and required architectures across ALL binaries
MOUNT_POINTS=()
cleanup_mounts() {
  for mp in "${MOUNT_POINTS[@]:-}"; do
    if [[ -n "$mp" && -d "$mp" ]]; then
      hdiutil detach "$mp" -quiet >/dev/null 2>&1 || hdiutil detach "$mp" -force -quiet >/dev/null 2>&1 || true
    fi
  done
}
trap cleanup_mounts EXIT

verify_dmg_contents() {
  local dmg_path="$1"
  local arch_kind="$2"
  local mp
  mp="$(mktemp -d "${TMPDIR:-/tmp}/oclix-verify-${arch_kind}.XXXXXX")"
  MOUNT_POINTS+=("$mp")

  hdiutil attach -nobrowse -readonly -mountpoint "$mp" "$dmg_path" -quiet
  local app="$mp/Oclix.app"
  if [[ ! -d "$app" ]]; then
    echo "DMG $dmg_path does not contain Oclix.app at root" >&2
    exit 1
  fi

  local plist="$app/Contents/Info.plist"
  local bid ver
  bid="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist")"
  ver="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")"
  if [[ "$bid" != "io.github.6667084.oclix" ]]; then
    echo "Unexpected CFBundleIdentifier in $dmg_path: $bid" >&2
    exit 1
  fi
  if [[ "$ver" != "$VERSION" ]]; then
    echo "Unexpected CFBundleShortVersionString in $dmg_path: $ver (expected $VERSION)" >&2
    exit 1
  fi

  local dr_out
  dr_out="$(codesign -d -r- "$app" 2>&1 || true)"
  if echo "$dr_out" | grep -q "cdhash"; then
    echo "Oclix.app inside $dmg_path has a cdhash-pinned Designated Requirement (breaks TCC persistence): $dr_out" >&2
    exit 1
  fi
  if ! echo "$dr_out" | grep -q 'identifier "io.github.6667084.oclix"'; then
    echo "Oclix.app inside $dmg_path is missing stable identifier Designated Requirement: $dr_out" >&2
    exit 1
  fi

  local binaries=(
    "$app/Contents/MacOS/Oclix"
    "$app/Contents/MacOS/cli/oclix"
    "$app/Contents/PlugIns/OclixFinderSync.appex/Contents/MacOS/OclixFinderSync"
  )
  for bin in "${binaries[@]}"; do
    if [[ ! -f "$bin" ]]; then
      echo "Missing required binary inside $dmg_path: $bin" >&2
      exit 1
    fi
    local archs
    archs="$(lipo -archs "$bin")"
    if [[ "$arch_kind" == "arm64" ]]; then
      if [[ "$archs" != "arm64" ]]; then
        echo "arm64 DMG binary $bin has unexpected archs: '$archs'" >&2
        exit 1
      fi
    else
      if [[ ! " $archs " =~ " arm64 " || ! " $archs " =~ " x86_64 " ]]; then
        echo "universal DMG binary $bin missing required slices (got '$archs', need arm64 + x86_64)" >&2
        exit 1
      fi
    fi
  done

  hdiutil detach "$mp" -quiet
  rmdir "$mp" 2>/dev/null || true
}

verify_dmg_contents "$ARM_DMG" "arm64"
verify_dmg_contents "$UNI_DMG" "universal"

# 4. Verify Casks/oclix.rb Ruby syntax, exact version, URLs, and recomputed DMG SHA-256 parity
ruby -c "$CASK_FILE" >/dev/null

ruby - "$CASK_FILE" "$VERSION" "$ARM_SHA" "$UNI_SHA" <<'RUBY'
cask_path, expected_ver, expected_arm, expected_intel = ARGV
content = File.read(cask_path)

ver = content[/^\s*version\s+"([^"]+)"/, 1]
arm_block = content[/on_arm\s+do(.*?)end/m, 1] || ""
intel_block = content[/on_intel\s+do(.*?)end/m, 1] || ""
arm_sha = arm_block[/sha256\s+"([0-9a-f]{64})"/, 1]
intel_sha = intel_block[/sha256\s+"([0-9a-f]{64})"/, 1]
arm_url = arm_block[/url\s+"([^"]+)"/, 1]
intel_url = intel_block[/url\s+"([^"]+)"/, 1]

expected_arm_url = 'https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg'
expected_intel_url = 'https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg'

abort "Cask version mismatch: got '#{ver}', expected '#{expected_ver}'" unless ver == expected_ver
abort "Cask arm64 SHA-256 mismatch: got '#{arm_sha}', expected '#{expected_arm}'" unless arm_sha == expected_arm
abort "Cask universal SHA-256 mismatch: got '#{intel_sha}', expected '#{expected_intel}'" unless intel_sha == expected_intel
abort "Cask arm64 URL mismatch: got '#{arm_url}'" unless arm_url == expected_arm_url
abort "Cask universal URL mismatch: got '#{intel_url}'" unless intel_url == expected_intel_url

puts "Verified all 6 assets, strict .sha256 filenames, Ed25519 v2 manifests, DMG arch slices & Casks/oclix.rb alignment for v#{expected_ver} (arm=#{arm_sha[0, 12]}..., universal=#{intel_sha[0, 12]}...)."
RUBY
