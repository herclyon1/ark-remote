#!/bin/zsh
# scripts/ark-release.sh — repo-local entrypoint for the D202 release gate.
# Canonical release script lives at ~/Money/styl-work/remote-ref/tools/ark-release.sh
# (resolves the D202 path-mismatch note where ~/Claude/ark-remote/scripts/ark-release.sh was absent).
#
# Usage:
#   scripts/ark-release.sh --preflight   read-only gate verification (no build/push/release)
#   scripts/ark-release.sh [args...]     delegates to canonical release script
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CANONICAL="$HOME/Money/styl-work/remote-ref/tools/ark-release.sh"
PARITY="$HOME/Money/styl-work/remote-ref/tools/ark-parity.py"
PY="/opt/homebrew/bin/python3"

if [[ ! -x "$CANONICAL" ]]; then
  echo "missing executable canonical release script: $CANONICAL" >&2
  exit 2
fi

if [[ "${1:-}" == "--preflight" ]]; then
  cd "$REPO_ROOT"
  zsh -n "$CANONICAL"
  "$PY" "$REPO_ROOT/scripts/check-android-symbols.py"
  "$PY" "$PARITY" --no-fetch "$REPO_ROOT"
  for SDK PLAT KEY in iphoneos iOS IPHONEOS_DEPLOYMENT_TARGET macosx macOS MACOSX_DEPLOYMENT_TARGET; do
    WANT="$(xcrun --sdk "$SDK" --show-sdk-version | cut -d. -f1-2)"
    grep -q "\.$PLAT(\"$WANT\")" Package.swift || { echo "Package.swift $PLAT target != $WANT" >&2; exit 1; }
    grep -q "^$KEY = $WANT\$" Darwin/ArkRemote.xcconfig || { echo "Darwin/ArkRemote.xcconfig $KEY != $WANT" >&2; exit 1; }
  done
  VER="$(sed -n 's/^MARKETING_VERSION = //p' Skip.env)"
  CHECKLIST="$HOME/Money/styl-work/BOARD/发版核对/${VER}.txt"
  [[ -f "$CHECKLIST" ]] || { echo "missing D202 checklist file: $CHECKLIST" >&2; exit 1; }
  echo "preflight OK: canonical=$CANONICAL ver=$VER checklist=$CHECKLIST"
  exit 0
fi

exec "$CANONICAL" "$@"
