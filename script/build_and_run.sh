#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
product=$(plutil -extract CFBundleExecutable raw "$root/Resources/Info.plist")
bundle="$root/.build/$product.app"
mode=${1:-run}
case "$mode" in
  run|--build|--verify|--verify-home|--verify-windows|--verify-proof|--verify-guide|--verify-work) ;;
  *) echo "Usage: $0 [--build|--verify|--verify-home|--verify-windows|--verify-proof|--verify-guide|--verify-work]" >&2; exit 2 ;;
esac
if [[ "$mode" == "--verify-proof" || "$mode" == "--verify-guide" ]]; then
  : "${LIGHTPRESS_VERIFY_ICC:?Set LIGHTPRESS_VERIFY_ICC to a readable RGB printer output ICC.}"
  [[ -r "$LIGHTPRESS_VERIFY_ICC" ]] || { echo "Cannot read the specified printer ICC." >&2; exit 1; }
fi
if [[ "$mode" == "--verify-work" ]]; then
  : "${LIGHTPRESS_WORK_FIXTURES:?Set LIGHTPRESS_WORK_FIXTURES to the directory containing both verification datasets named in this script.}"
  for profile in BC-PuraSmooth Moab-Lasal-Photo-Matte-230; do
    [[ -d "$LIGHTPRESS_WORK_FIXTURES/$profile" ]] || { echo "Missing integration dataset: $profile" >&2; exit 1; }
  done
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/LightpressPrinterProfiler-build.XXXXXX")
minimum=$(plutil -extract LSMinimumSystemVersion raw "$root/Resources/Info.plist")
for arch in arm64 x86_64; do
  xcrun swiftc -O -module-name LightpressPrinterProfiler -target "$arch-apple-macosx$minimum" -module-cache-path "${TMPDIR:-/tmp}/LightpressPrinterProfiler-swift-modules" "$root"/Sources/*.swift -o "$work/$product-$arch"
done
xcrun lipo -create "$work/$product-arm64" "$work/$product-x86_64" -output "$work/$product"
rm "$work/$product-arm64" "$work/$product-x86_64"
mkdir -p "$root/.build"
stage=$(mktemp -d "$root/.build/.package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
staged="$stage/$product.app"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources/Help"
cp "$root/Resources/Info.plist" "$staged/Contents/"
cp "$root/Resources/preview-reference.cgats" "$root/Resources/AppIcon.icns" "$root"/Resources/quality-*.png "$staged/Contents/Resources/"
cp "$root/script/mock-chartread.sh" "$root/script/mock-spotread.sh" "$root/script/mock-instruments.tsv" "$staged/Contents/Resources/"
cp "$root"/Resources/Help/* "$staged/Contents/Resources/Help/"
mv "$work/$product" "$staged/Contents/MacOS/$product"
codesign --force --sign - --timestamp=none "$staged"
# Publish a complete signed bundle. Copying into an old app would sign obsolete resources too.
xcrun swift -module-cache-path "${TMPDIR:-/tmp}/LightpressPrinterProfiler-swift-modules" - "$staged" "$bundle" <<'SWIFT'
import Foundation
let files = FileManager.default
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let target = URL(fileURLWithPath: CommandLine.arguments[2])
do {
    try files.moveItem(at: source, to: target)
} catch CocoaError.fileWriteFileExists {
    _ = try files.replaceItemAt(target, withItemAt: source, options: .usingNewMetadataOnly)
}
SWIFT
echo "Built $bundle"
if [[ "$mode" == "--build" ]]; then exit 0; fi
if [[ "$mode" == "run" ]]; then open -n "$bundle"; exit 0; fi

echo "Verification output: $work"
verify() {
  local name=$1 success=$2
  shift 2
  open -n -g -W --stdout "$work/$name.log" --stderr "$work/$name.err" "$bundle" --args "$@"
  cat "$work/$name.log"
  if ! grep -Fq "$success" "$work/$name.log"; then
    cat "$work/$name.err" >&2
    echo "$name did not complete" >&2
    exit 1
  fi
}
if [[ "$mode" == "--verify" ]]; then
  verify sessions "Verified native reading session heads" --verify --reading-session-check --verification-directory "$work/Sessions"
  verify build-options "Verified native Build setup" --verify --build-options-check --verification-directory "$work/Build Options"
  verify remediation "Verified native sampled target generation" --verify --remediation-check --verification-directory "$work/Remediation"
  verify generate "Verified Generate draft cuts" --verify --generate-check --verification-directory "$work/Generate"
  verify saved-layout "Verified saved target selection" --verify --saved-layout-check --verification-directory "$work/Saved layout"
  verify revision "Verified workspace transfer" --verify --revision-check --verification-directory "$work/Workflow revision"
  verify revision-reopen "Verified recovery after relaunch" --verify --revision-reopen-check --verification-directory "$work/Workflow revision"
fi
if [[ "$mode" == "--verify" || "$mode" == "--verify-home" ]]; then
  verify home "Verified project search" --verify --home-check --verification-directory "$work/Home-${work##*.}"
  if [[ "$mode" == "--verify-home" ]]; then exit 0; fi
fi
if [[ "$mode" == "--verify" || "$mode" == "--verify-windows" ]]; then
  verify windows "Verified workspace, auxiliary windows and inspector sizing." --verify --window-check --verification-directory "$work/Windows-${work##*.}"
  if [[ "$mode" == "--verify-windows" ]]; then exit 0; fi
fi
if [[ "$mode" == "--verify-proof" ]]; then
  verify proof "Verified matched intent pixels" --verify --proof-check --verify-icc "$LIGHTPRESS_VERIFY_ICC" --verification-directory "$work"
  exit 0
fi
if [[ "$mode" == "--verify-guide" ]]; then
  verify guide "Verified printed-sheet guide sequence." --verify --guide-check --verify-icc "$LIGHTPRESS_VERIFY_ICC" --verification-directory "$work/Guide"
  exit 0
fi
if [[ "$mode" == "--verify-work" ]]; then
  mkdir -p "$work/Sources"
  for profile in BC-PuraSmooth Moab-Lasal-Photo-Matte-230; do
    cp -R "$LIGHTPRESS_WORK_FIXTURES/$profile" "$work/Sources/"
    chmod -R a-w "$work/Sources/$profile"
  done
  v4="${LIGHTPRESS_V4_FIXTURE:-/Library/Application Support/Adobe/Color/Profiles/BlackWhite.icc}"
  [[ -r "$v4" ]] || { echo "Set LIGHTPRESS_V4_FIXTURE to a v4 printer ICC." >&2; exit 1; }
  verify inspect "Verified imported sessions" --verify --work-check --verification-directory "$work" --large-work-text --v4 "$v4"
  mv "$work/Sources" "$work/Moved sources"
  verify restored "Verified editable Moab project round trip" --verify --work-check --verification-directory "$work/Restore Library" --restore-project "$work/Verification project"
  verify kept "Verified reopened work" --verify --work-check --work-reopen --verification-directory "$work"
  verify portable "Verified reopened work" --verify --work-check --work-reopen --portable --verification-directory "$work"
  exit 0
fi
fixture="${LIGHTPRESS_VERIFY_ICC:-/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc}"
[[ -r "$fixture" ]] || { echo "Set LIGHTPRESS_VERIFY_ICC to a readable printer ICC." >&2; exit 1; }
verify workflow "Verified 48 slots, 12 replacements" --verify --verify-icc "$fixture" --preview "$work/preview.png" --verification-directory "$work"
verify relaunch "Verified workspace frame" --verify --relaunch-check --verification-directory "$work"
verify layout "Verified 45, 90 and 150 dpi TIFFs" --layout --layout-proof "$work" --target-io-proof --verification-directory "$work/Layout"
verify profiling "Verified profiling workflows" --verify --profiling-check --verification-directory "$work/Profiling verification"
