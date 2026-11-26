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
  "$PY" "$PARITY" --no-fetch "$REPO_ROOT"
  "$PY" "$NATIVE_LINT_SCRIPT" "$REPO_ROOT"
  for SDK PLAT KEY in iphoneos iOS IPHONEOS_DEPLOYMENT_TARGET macosx macOS MACOSX_DEPLOYMENT_TARGET; do
    WANT="$(xcrun --sdk "$SDK" --show-sdk-version | cut -d. -f1-2)"
    grep -q "\.$PLAT(\"$WANT\")" Package.swift || { echo "Package.swift $PLAT target != $WANT" >&2; exit 1; }
    grep -q "^$KEY = $WANT\$" Darwin/ArkRemote.xcconfig || { echo "Darwin/ArkRemote.xcconfig $KEY != $WANT" >&2; exit 1; }
  done
  VER="$(sed -n 's/^MARKETING_VERSION = //p' Skip.env)"
  CHECKLIST="$HOME/Money/styl-work/BOARD/发版核对/${VER}.txt"
  OKH="$(git rev-parse --short=7 HEAD)"
  [[ "$(git diff --name-only HEAD^ HEAD)" == Skip.env ]] && OKH="$OKH|$(git rev-parse --short=7 HEAD^)"
  "$PY" - "$VER" "$OKH" <<'PY' || exit 1
import sys, re, pathlib
ver, head = sys.argv[1], sys.argv[2]
p = pathlib.Path.home() / 'Money/styl-work/BOARD/发版核对' / f'{ver}.txt'
if not p.exists():
    sys.exit(f'没有发版核对单 {p}：交版前要拿这版把复查单逐条重核（D202）')
L = [l.rstrip() for l in p.read_text(encoding='utf-8').splitlines() if l.strip()]
if not L or not re.match(r'提交\s+(' + head + r')\b', L[0]):
    sys.exit(f'核对单第一行不是「提交 {head}」：单子不是对着这次提交核的（实为 {L[0] if L else ""}）')
items = [l for l in L[1:] if l.lstrip().startswith('- ')]
bad = [l for l in items if not re.match(r'\s*- (已齐|不改（D\d+）)', l)]
if len(items) < 10:
    sys.exit(f'核对单只有 {len(items)} 条，复查单不止这些')
if bad:
    sys.exit('核对单还有没清的：\n' + '\n'.join(bad[:10]))
print(f'checklist OK {len(items)} 条')
PY
  echo "preflight OK: canonical=$CANONICAL ver=$VER head=$(git rev-parse --short=7 HEAD) checklist=$CHECKLIST"
  exit 0
fi

exec "$CANONICAL" "$@"
