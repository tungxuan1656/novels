#!/usr/bin/env bash
set -euo pipefail

# distribute.sh — Build one app's Release IPA and upload it to Diawi via Fastlane.
# Usage: ./scripts/distribute.sh <novels|abook> [fastlane options...]

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

usage() {
  cat <<'EOF'
Usage: ./scripts/distribute.sh <novels|abook> [fastlane options...]

Builds the selected app's Release IPA and uploads it to Diawi via Fastlane.
Under the hood: bundle exec fastlane ios distribute app:<name>

Examples:
  ./scripts/distribute.sh novels
  ./scripts/distribute.sh abook
  ./scripts/distribute.sh abook export_method:ad-hoc
  ./scripts/distribute.sh abook output_name:abook-prerelease.ipa
  ./scripts/distribute.sh abook path:build/ios/abook/app-release.ipa

Paths passed via path:... are resolved from the repo root.
The app is selected only by the first argument; extra app:... options are rejected.

Environment:
  DIAWI_TOKEN  Required; export it in the shell (or .env, loaded by Fastlane).
EOF
}

if [ "$#" -eq 0 ]; then
  usage >&2
  exit 2
fi

case "$1" in
  -h|--help)
    usage
    exit 0
    ;;
  novels|abook)
    APP="$1"
    shift
    ;;
  *)
    echo "Unknown app: $1 (expected: novels or abook)" >&2
    usage >&2
    exit 2
    ;;
esac

for arg in "$@"; do
  case "$arg" in
    [aA][pP][pP]:*)
      echo "Do not pass '$arg'; the app is selected only by the first argument (${APP})." >&2
      exit 2
      ;;
  esac
done

if ! command -v bundle >/dev/null 2>&1; then
  echo "bundler not found; install Ruby with Bundler (gem install bundler)." >&2
  exit 1
fi

# Keep gems inside the repo so Bundler never writes to system gem directories.
export BUNDLE_PATH="${BUNDLE_PATH:-$REPO_ROOT/vendor/bundle}"
export BUNDLE_GEMFILE="$REPO_ROOT/Gemfile"

if ! bundle check >/dev/null 2>&1; then
  echo "Installing Fastlane gems with Bundler (bundle install)..." >&2
  bundle install
fi

exec env APP="$APP" bundle exec fastlane ios distribute app:"$APP" "$@"
