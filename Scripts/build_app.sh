#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
MODE="${2:-preview}"
JOBS="${SWIFT_JOBS:-2}"
if [[ -n "${BENCH_SIGN_IDENTITY:-}" ]]; then
  IDENTITY="$BENCH_SIGN_IDENTITY"
  IDENTITY_SOURCE="caller"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"Bench Local Dev"'; then
  IDENTITY="Bench Local Dev"
  IDENTITY_SOURCE="local-cert"
else
  IDENTITY="-"
  IDENTITY_SOURCE="adhoc"
fi
VERSION="1.0.1"
BUILD_NUMBER="$(date -u +%Y%m%d%H%M%S)"
case "$CONFIG" in debug|release) ;; *) echo "Expected debug or release" >&2; exit 2;; esac
case "$MODE" in
  preview)
    APP_NAME="Bench Preview"
    BUNDLE_ID="com.ben.bench.preview"
    URL_SCHEME="bench-preview"
    DATA_DIRECTORY="Bench Preview"
    ;;
  production)
    APP_NAME="Bench"
    BUNDLE_ID="com.ben.bench"
    URL_SCHEME="bench"
    DATA_DIRECTORY="Bench"
    ;;
  *) echo "Expected preview (default) or production" >&2; exit 2;;
esac

# Never build over an existing/running .app. Every artifact has a unique directory.
cd "$ROOT"
ARTIFACTS="$ROOT/artifacts"
mkdir -p "$ARTIFACTS"
STAGING="$(mktemp -d "$ARTIFACTS/.stage.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/$APP_NAME.app"
SCRATCH="$ROOT/.build-review"
echo "▸ Building $APP_NAME ($CONFIG, $MODE)…"
# Compile separately: multi-arch SwiftPM requires full Xcode's xcbuild,
# while two single-arch builds plus lipo also work with Command Line Tools.
BINS=()
for ARCH in arm64 x86_64; do
    ARCH_SCRATCH="$SCRATCH-$ARCH"
    swift build --scratch-path "$ARCH_SCRATCH" -c "$CONFIG" --arch "$ARCH" --jobs "$JOBS"
    BIN_DIR="$(swift build --scratch-path "$ARCH_SCRATCH" -c "$CONFIG" --arch "$ARCH" --show-bin-path)"
    BIN="$BIN_DIR/Bench"
    if [[ ! -x "$BIN" ]]; then echo "Binary not found: $BIN" >&2; exit 1; fi
    lipo "$BIN" -verify_arch "$ARCH"
    BINS+=("$BIN")
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/Bench"
lipo "$APP/Contents/MacOS/Bench" -verify_arch arm64 x86_64
# Tiny standalone universal launcher used to create the zero-overhead Dock pseudo-Launchpad app.
LAUNCHER_ARM64="$STAGING/BenchLaunchpadLauncher-arm64"
LAUNCHER_X86="$STAGING/BenchLaunchpadLauncher-x86_64"
clang -Os -fobjc-arc -arch arm64 -mmacosx-version-min=13.0 "$ROOT/Scripts/launchpad_launcher.m" -framework Cocoa -o "$LAUNCHER_ARM64"
clang -Os -fobjc-arc -arch x86_64 -mmacosx-version-min=13.0 "$ROOT/Scripts/launchpad_launcher.m" -framework Cocoa -o "$LAUNCHER_X86"
lipo -create "$LAUNCHER_ARM64" "$LAUNCHER_X86" -output "$APP/Contents/Helpers/BenchLaunchpadLauncher"
lipo "$APP/Contents/Helpers/BenchLaunchpadLauncher" -verify_arch arm64 x86_64
rm -f "$LAUNCHER_ARM64" "$LAUNCHER_X86"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Launchpad Dock-tile icon (used by standalone pseudo-Launchpad helper app).
cp "$ROOT/Resources/BenchLaunchpad.icns" "$APP/Contents/Resources/BenchLaunchpad.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>CFBundleDisplayName</key><string>${APP_NAME}</string>
<key>CFBundleName</key><string>${APP_NAME}</string>
<key>CFBundleExecutable</key><string>Bench</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION}</string>
<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>${BUNDLE_ID}</string>
<key>CFBundleURLSchemes</key><array><string>${URL_SCHEME}</string></array>
</dict></array>
<key>BenchURLScheme</key><string>${URL_SCHEME}</string>
<key>BenchDataDirectoryName</key><string>${DATA_DIRECTORY}</string>
<key>BenchPreviewBuild</key><$( [[ "$MODE" == preview ]] && printf true || printf false )/>
<key>NSHumanReadableCopyright</key><string>Personal workbench. Built locally.</string>
<key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# No identifier-only DR; retain the signing tool's identity-bound requirement.
# A caller-selected identity must succeed; never silently fall back to ad-hoc.
if [[ "$IDENTITY_SOURCE" == 'adhoc' ]]; then
  echo '▸ Signing ad-hoc (hash-bound; updates may need reauthorization).'
elif [[ "$IDENTITY_SOURCE" == 'local-cert' ]]; then
  echo '▸ Signing with local certificate "Bench Local Dev" (stable across updates).'
else
  echo '▸ Signing with caller-selected identity.'
fi
codesign --force --sign "$IDENTITY" --timestamp=none "$APP/Contents/Helpers/BenchLaunchpadLauncher"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
codesign --verify --deep --strict --all-architectures "$APP"
codesign -d -r- "$APP" > "$STAGING/signing.txt" 2>&1
{
  printf 'mode=%s\nversion=%s\nbuild=%s\nbundle=%s\nscheme=%s\n' "$MODE" "$VERSION" "$BUILD_NUMBER" "$BUNDLE_ID" "$URL_SCHEME"
  printf 'source_revision='; git rev-parse HEAD
  printf 'working_tree_changes:\n'; git status --short
  printf 'binary_sha256:\n'; shasum -a 256 "$APP/Contents/MacOS/Bench"
  printf 'source_tree_sha256:\n'
  python3 - <<'PY'
from pathlib import Path
from hashlib import sha256
root = Path.cwd()
files = sorted([root / 'Package.swift', *root.glob('Sources/**/*.swift'), *root.glob('Scripts/*')])
hash_value = sha256()
for path in files:
    if path.is_file():
        hash_value.update(path.relative_to(root).as_posix().encode() + b'\0')
        hash_value.update(path.read_bytes())
        hash_value.update(b'\0')
print(hash_value.hexdigest())
PY
} > "$STAGING/build-manifest.txt"
SUFFIX="${STAGING##*.}"
FINAL="$ARTIFACTS/$VERSION-$BUILD_NUMBER-$MODE-$SUFFIX"
# Validate metadata, identity and binary hash before publishing the staging directory.
python3 "$ROOT/Scripts/verify_artifact.py" "$APP"
mv "$STAGING" "$FINAL"
trap - EXIT
printf '▸ Built (not installed or launched): %s\n' "$FINAL/$APP_NAME.app"
du -sh "$FINAL/$APP_NAME.app"
