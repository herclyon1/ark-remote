#!/bin/zsh
# scripts/ark-release.sh — repo-local entrypoint for the release script.
# Canonical release script lives at ~/Money/styl-work/remote-ref/tools/ark-release.sh
#
# Usage:
#   scripts/ark-release.sh --preflight   read-only gate verification (no build/push/release)
#   scripts/ark-release.sh [args...]     delegates to canonical release script
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CANONICAL="$HOME/Money/styl-work/remote-ref/tools/ark-release.sh"
PARITY="$HOME/Money/styl-work/remote-ref/tools/ark-parity.py"
NATIVE_LINT_SCRIPT="$HOME/Money/styl-work/remote-ref/tools/ark-native-lint.py"
PY="/opt/homebrew/bin/python3"

if [[ ! -x "$CANONICAL" ]]; then
  echo "missing executable canonical release script: $CANONICAL" >&2
  exit 2
fi

if [[ "${1:-}" == "--preflight" ]]; then
  cd "$REPO_ROOT"
  zsh -n "$CANONICAL"
  "$PY" "$REPO_ROOT/scripts/check-android-symbols.py"
  "$PY" "$REPO_ROOT/scripts/check-vendored-skip-ui.py" "$REPO_ROOT"
  "$PY" "$PARITY" --no-fetch "$REPO_ROOT"
  "$PY" "$NATIVE_LINT_SCRIPT" "$REPO_ROOT"
  for SDK PLAT KEY in iphoneos iOS IPHONEOS_DEPLOYMENT_TARGET macosx macOS MACOSX_DEPLOYMENT_TARGET; do
    WANT="$(xcrun --sdk "$SDK" --show-sdk-version | cut -d. -f1-2)"
    grep -q "\.$PLAT(\"$WANT\")" Package.swift || { echo "Package.swift $PLAT target != $WANT" >&2; exit 1; }
    grep -q "^$KEY = $WANT\$" Darwin/ArkRemote.xcconfig || { echo "Darwin/ArkRemote.xcconfig $KEY != $WANT" >&2; exit 1; }
  done
  VER="$(sed -n 's/^MARKETING_VERSION = //p' Skip.env)"
  echo "preflight OK: canonical=$CANONICAL ver=$VER head=$(git rev-parse --short=7 HEAD)"
  exit 0
fi

cleanup_gradle_daemons() {
  if command -v gradle >/dev/null 2>&1; then
    gradle --stop >/dev/null 2>&1 || true
  fi
  pkill -f "KotlinCompileDaemon.*kotlin-compiler-in-arkremote" 2>/dev/null || true
}
trap cleanup_gradle_daemons EXIT
"$CANONICAL" "$@"
