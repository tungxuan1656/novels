#!/usr/bin/env bash
set -euo pipefail

cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

QUICK=0
APP="all"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --quick|-q)
      QUICK=1
      shift
      ;;
    --app)
      if [ "$#" -lt 2 ]; then
        echo "Missing value for --app (expected: novels, abook, or all)" >&2
        exit 2
      fi
      APP="$2"
      shift 2
      ;;
    --app=*)
      APP="${1#--app=}"
      shift
      ;;
    --help|-h)
      echo "Usage: ./init.sh [--quick] [--app novels|abook|all]"
      echo "  --quick, -q           Format + lint only; skip build and unit tests"
      echo "  --app <target>        Select novels, abook, or all (default: all)"
      echo "  --help, -h            Show this help"
      echo "Full verification: format + lint + platform builds + focused unit tests"
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (use --help)" >&2
      exit 2
      ;;
  esac
done

case "$APP" in
  novels|abook|all) ;;
  *)
    echo "Unknown app target: $APP (expected: novels, abook, or all)" >&2
    exit 2
    ;;
esac

run_check() {
  echo "RUN  $*"
  if "$@"; then
    echo "PASS $*"
  else
    local status=$?
    echo "FAIL $* (exit $status)" >&2
    return "$status"
  fi
}

require_tool() {
  if ! command -v "$1" >/dev/null; then
    echo "Required tool missing: $1; run bash scripts/setup.sh" >&2
    return 1
  fi
}

run_check require_tool swiftformat
case "$APP" in
  novels) run_check swiftformat --lint apps/novels apps/novelsTests --verbose ;;
  abook) run_check swiftformat --lint apps/abook apps/abookTests --verbose ;;
  all) run_check swiftformat --lint apps --verbose ;;
esac

run_check require_tool swiftlint
case "$APP" in
  novels) run_check swiftlint lint --strict apps/novels apps/novelsTests ;;
  abook) run_check swiftlint lint --strict apps/abook apps/abookTests ;;
  all) run_check swiftlint lint --strict apps ;;
esac

if [ "$QUICK" -eq 1 ]; then
  echo "SKIP build and unit tests (--quick)"
  echo "=== Quick verification passed ($APP: format + lint only) ==="
  exit 0
fi

verify_novels() {
  run_check xcodebuild build -project apps/novels.xcodeproj -scheme novels \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -quiet
  run_check xcodebuild build -project apps/novels.xcodeproj -scheme novels \
    -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet
  run_check xcodebuild test -project apps/novels.xcodeproj -scheme novels \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" \
    -only-testing:novelsTests -parallel-testing-enabled NO -quiet
}

verify_pi_mobile_bundle() {
  local dist_dir="engines/pi-mobile/dist"
  if [ ! -f "$dist_dir/engine.js" ] || [ ! -f "$dist_dir/index.html" ] || [ ! -f "$dist_dir/quickjs.wasm" ]; then
    echo "Missing prebuilt pi-mobile bundle in $dist_dir; run: cd engines/pi-mobile && npm ci && npm run build" >&2
    return 1
  fi
  if grep -Eq 'from[[:space:]]+["'\'']node:|["'\'']node:(fs|fs/promises|os|http|https|net|tls|child_process|crypto|path|util)["'\'']|\bimportNodeModule\b|esbuild-wasm|pi-coding-agent|pi-tui|pi-mcp' "$dist_dir/engine.js"; then
    echo "Forbidden Node built-in or excluded package detected in $dist_dir/engine.js" >&2
    return 1
  fi
  if ! command -v npm >/dev/null; then
    echo "Required tool missing for full ABook verification: npm (Node >=22.19.0)" >&2
    return 1
  fi
  if [ ! -d "engines/pi-mobile/node_modules" ]; then
    echo "Missing engines/pi-mobile/node_modules; run: cd engines/pi-mobile && npm ci && npm run build" >&2
    return 1
  fi
  (cd engines/pi-mobile && npm run typecheck && npm test)
}

verify_abook() {
  run_check verify_pi_mobile_bundle
  run_check xcodebuild build -project apps/abook.xcodeproj -scheme abook \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" -quiet
  run_check xcodebuild build -project apps/abook.xcodeproj -scheme abook \
    -destination "platform=iOS Simulator,name=iPad,OS=26.2" -quiet
  run_check xcodebuild build -project apps/abook.xcodeproj -scheme abook \
    -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO -quiet
  run_check xcodebuild test -project apps/abook.xcodeproj -scheme abook \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5" \
    -only-testing:abookTests -parallel-testing-enabled NO -quiet
}

case "$APP" in
  novels) verify_novels ;;
  abook) verify_abook ;;
  all)
    verify_novels
    verify_abook
    ;;
esac

echo "=== Verification passed ($APP) ==="
