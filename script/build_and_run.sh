#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
product=$(plutil -extract CFBundleExecutable raw "$root/Resources/Info.plist")
bundle="$root/.build/$product.app"
mode=${1:-run}
case "$mode" in
  run|--build|--verify-all|--verify-headless|--verify-background|--verify-safety|--verify-project-data|--verify-patch-sources|--verify-patch-source-ui|--verify|--verify-project|--verify-home|--verify-windows|--verify-proof|--verify-proof-core|--verify-guide|--verify-work) ;;
  *) echo "Usage: $0 [--build|--verify-all|--verify-headless|--verify-background|--verify-safety|--verify-project-data|--verify-patch-sources|--verify-patch-source-ui|--verify|--verify-project|--verify-home|--verify-windows|--verify-proof|--verify-proof-core|--verify-guide|--verify-work]" >&2; exit 2 ;;
esac
if [[ "$mode" == "--verify-all" || "$mode" == "--verify-proof" || "$mode" == "--verify-proof-core" || "$mode" == "--verify-guide" ]]; then
  : "${LIGHTPRESS_VERIFY_ICC:?Set LIGHTPRESS_VERIFY_ICC to a readable RGB printer output ICC.}"
  [[ -r "$LIGHTPRESS_VERIFY_ICC" ]] || { echo "Cannot read the specified printer ICC." >&2; exit 1; }
fi
if [[ "$mode" == "--verify-work" || "$mode" == "--verify-all" ]]; then
  : "${LIGHTPRESS_WORK_FIXTURES:?Set LIGHTPRESS_WORK_FIXTURES to the directory containing both verification datasets named in this script.}"
  if [[ -n "${LIGHTPRESS_V4_FIXTURE:-}" && ! -r "$LIGHTPRESS_V4_FIXTURE" ]]; then
    echo "Set LIGHTPRESS_V4_FIXTURE to a readable v4 printer ICC that supports paper simulation." >&2
    exit 1
  fi
  if [[ -n "${LIGHTPRESS_TEST_F8:-}" && ( "${LIGHTPRESS_TEST_F8}" != /* || ! -f "${LIGHTPRESS_TEST_F8}" || ! -r "${LIGHTPRESS_TEST_F8}" ) ]]; then
    echo "Set LIGHTPRESS_TEST_F8 to the absolute path of a readable F8.sp." >&2
    exit 1
  fi
  for profile in BC-PuraSmooth Moab-Lasal-Photo-Matte-230; do
    [[ -d "$LIGHTPRESS_WORK_FIXTURES/$profile" ]] || { echo "Missing integration dataset: $profile" >&2; exit 1; }
  done
fi

is_headless_suite() {
  case "$1" in
    --verify-background|--verify-safety|--verify-patch-sources|--verify-project-data|--verify-proof-core) return 0 ;;
    *) return 1 ;;
  esac
}

# Running outside the bundle avoids app registration during headless checks
headless() (
  local mode=$1 work=$2 success
  shift 2
  case "$mode" in
    --verify-background) success="Verified target generation, sheet and roll layout" ;;
    --verify-safety) success="Verified safety checks." ;;
    --verify-patch-sources) success="Verified Patch Design sources and prepared output." ;;
    --verify-work-fixtures) success="Verified work fixtures for ArgyllCMS" ;;
    --verify-project-data) success="Verified project data." ;;
    --verify-proof-core) success="Verified proof controls and layouts"; set -- --verify-icc "$LIGHTPRESS_VERIFY_ICC" ;;
    *) exit 2 ;;
  esac
  mkdir -p "$work/home/Library/Preferences" "$work/tmp"
  cp "$root/Resources/preview-reference.cgats" "$root/script/mock-chartread.sh" "$root/script/mock-spotread.sh" "$root/script/mock-instruments.tsv" "$work/"
  export CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp"
  "$work/BackgroundChecks" --verify "--${mode#--verify-}-check" --verification-directory "$work" "$@" | tee "$work/check.log"
  grep -Fq "$success" "$work/check.log" || { echo "$mode did not complete" >&2; exit 1; }
)

work=$(mktemp -d "${TMPDIR:-/tmp}/LightpressPrinterProfiler-build.XXXXXX")
minimum=$(plutil -extract LSMinimumSystemVersion raw "$root/Resources/Info.plist")
if [[ "$mode" == "--verify-headless" ]] || is_headless_suite "$mode"; then
  echo "Verification output: $work"
  xcrun swiftc -O -j 6 -module-name LightpressPrinterProfiler -target "$(uname -m)-apple-macosx$minimum" -module-cache-path "$root/.build/module-cache" "$root"/Sources/*.swift -o "$work/BackgroundChecks"
  if [[ "$mode" == "--verify-headless" ]]; then
    for suite in --verify-safety --verify-project-data --verify-patch-sources --verify-background; do
      check="$work/${suite#--verify-}"
      mkdir -p "$check"
      cp "$work/BackgroundChecks" "$check/"
      headless "$suite" "$check"
    done
  else
    headless "$mode" "$work"
  fi
  exit 0
fi
for arch in arm64 x86_64; do
  xcrun swiftc -O -j 6 -module-name LightpressPrinterProfiler -target "$arch-apple-macosx$minimum" -module-cache-path "$root/.build/module-cache" "$root"/Sources/*.swift -o "$work/$product-$arch"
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
cp -R "$root/Resources/Sidebar" "$staged/Contents/Resources/"
cp "$root"/Resources/Help/* "$staged/Contents/Resources/Help/"
mv "$work/$product" "$staged/Contents/MacOS/$product"
codesign --force --sign - --timestamp=none "$staged"
# Signing an old bundle could include obsolete resources
xcrun swift -module-cache-path "$root/.build/module-cache" - "$staged" "$bundle" <<'SWIFT'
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

run_suite() (
local mode=$1 work=$2
mkdir -p "$work"
echo "Verification output: $work"
if is_headless_suite "$mode"; then
  cp "$bundle/Contents/MacOS/$product" "$work/BackgroundChecks"
  headless "$mode" "$work"
  exit 0
fi
verify() {
  local name=$1 success=$2
  shift 2
  if [[ "$mode" == "--verify-work" && -n "${LIGHTPRESS_TEST_F8:-}" ]]; then set -- "$@" --verify-f8 "$LIGHTPRESS_TEST_F8"; fi
  open -n -g -W --stdout "$work/$name.log" --stderr "$work/$name.err" "$bundle" --args "$@"
  cat "$work/$name.log"
  if ! grep -Fq "$success" "$work/$name.log"; then
    cat "$work/$name.err" >&2
    echo "$name did not complete" >&2
    exit 1
  fi
}
if [[ "$mode" == "--verify-patch-source-ui" ]]; then
  verify patch-source-ui "Verified source review" --verify --patch-source-ui-check --verification-directory "$work/Patch sources"
  exit 0
fi
if [[ "$mode" == "--verify" || "$mode" == "--verify-project" ]]; then
  mkdir -p "$work/Data"
  cp "$bundle/Contents/MacOS/$product" "$work/Data/BackgroundChecks"
  headless --verify-project-data "$work/Data"
  verify project "Verified project workflow" --verify --project-workflow-check --verification-directory "$work/Project"
  if [[ "$mode" == "--verify-project" ]]; then exit 0; fi
fi
if [[ "$mode" == "--verify" ]]; then
  verify sessions "Verified Current Work discard waits for a fresh patch" --verify --reading-session-check --verification-directory "$work/Sessions"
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
  set -- --verify --work-check --verification-directory "$work" --large-work-text
  if [[ -n "${LIGHTPRESS_V4_FIXTURE:-}" ]]; then set -- "$@" --v4 "$LIGHTPRESS_V4_FIXTURE"; fi
  gray="/Library/Application Support/Adobe/Color/Profiles/BlackWhite.icc"
  if [[ -r "$gray" ]]; then set -- "$@" --gray-proof "$gray"; fi
  verify inspect "Verified imported sessions" "$@"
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
)

if [[ "$mode" == "--verify-all" || "$mode" == "--verify-work" ]]; then
  mkdir -p "$work/work-fixtures"
  cp "$bundle/Contents/MacOS/$product" "$work/work-fixtures/BackgroundChecks"
  headless --verify-work-fixtures "$work/work-fixtures"
fi
if [[ "$mode" == "--verify-all" ]]; then
  for suite in --verify-background --verify-safety --verify-patch-sources --verify-proof-core --verify-proof --verify-patch-source-ui --verify --verify-guide --verify-work; do
    run_suite "$suite" "$work/${suite#--}"
  done
else
  run_suite "$mode" "$work"
fi
