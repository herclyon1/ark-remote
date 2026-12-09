#!/opt/homebrew/bin/python3
"""Informational version-drift check for Vendor/skip-ui (4-01).

Compares Vendor/skip-ui/VENDORED.md's pinned skip-ui version against:
  1. Package.resolved (skip / skip-fuse-ui / skip-model pins, and any skip-ui pin if un-vendored),
  2. .build/checkouts/skip-fuse-ui/Package.swift's minimum skip-ui requirement (when present locally),
  3. Upstream https://github.com/skiptools/skip-ui.git semver tags when online (short timeout, never blocks offline).

Always exits 0 by default (non-blocking preflight notice); pass --strict to exit 1 on drift.
"""
import argparse
import json
import os
import pathlib
import re
import subprocess
import sys

SEMVER_RE = re.compile(r"(\d+)\.(\d+)\.(\d+)")


def parse_semver(text: str) -> tuple[int, int, int] | None:
    m = SEMVER_RE.search(text or "")
    return tuple(int(g) for g in m.groups()) if m else None


def fmt_ver(v: tuple[int, int, int]) -> str:
    return f"{v[0]}.{v[1]}.{v[2]}"


def read_vendored_meta(vendored_md: pathlib.Path) -> tuple[tuple[int, int, int] | None, str | None]:
    text = vendored_md.read_text(encoding="utf-8")
    m_ver = re.search(r"skip-ui\s+\*\*(\d+\.\d+\.\d+)\*\*", text)
    m_rev = re.search(r"revision\s+`([0-9a-f]{7,40})`", text, re.IGNORECASE)
    return (parse_semver(m_ver.group(1)) if m_ver else None, m_rev.group(1) if m_rev else None)


def read_resolved_pins(resolved_path: pathlib.Path) -> dict[str, str]:
    if not resolved_path.is_file():
        return {}
    data = json.loads(resolved_path.read_text(encoding="utf-8"))
    pins: dict[str, str] = {}
    for pin in data.get("pins", []):
        ident = pin.get("identity")
        ver = (pin.get("state") or {}).get("version")
        if ident and ver:
            pins[ident] = ver
    return pins


def read_skip_fuse_ui_min(repo_root: pathlib.Path) -> tuple[int, int, int] | None:
    pkg = repo_root / ".build/checkouts/skip-fuse-ui/Package.swift"
    if not pkg.is_file():
        return None
    text = pkg.read_text(encoding="utf-8")
    m = re.search(r'skip-ui\.git"\s*,\s*(?:from:\s*)?"(\d+\.\d+\.\d+)"', text)
    return parse_semver(m.group(1)) if m else None


def read_vendored_floors(repo_root: pathlib.Path) -> dict[str, tuple[int, int, int]]:
    pkg = repo_root / "Vendor/skip-ui/Package.swift"
    if not pkg.is_file():
        return {}
    text = pkg.read_text(encoding="utf-8")
    floors: dict[str, tuple[int, int, int]] = {}
    for dep in ("skip", "skip-model", "skip-foundation"):
        m = re.search(rf'{re.escape(dep)}\.git"\s*,\s*(?:from:\s*)?"(\d+\.\d+\.\d+)"', text)
        if m:
            v = parse_semver(m.group(1))
            if v:
                floors[dep] = v
    return floors


def fetch_upstream_latest(timeout_s: int = 5) -> tuple[tuple[int, int, int], str] | None:
    try:
        proc = subprocess.run(
            [
                "git",
                "-c",
                "http.lowSpeedLimit=1",
                "-c",
                f"http.lowSpeedTime={max(2, timeout_s - 1)}",
                "ls-remote",
                "--tags",
                "--refs",
                "https://github.com/skiptools/skip-ui.git",
            ],
            capture_output=True,
            text=True,
            timeout=timeout_s,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    best: tuple[tuple[int, int, int], str] | None = None
    for line in proc.stdout.splitlines():
        parts = line.strip().split()
        if len(parts) != 2:
            continue
        rev, ref = parts
        m = re.fullmatch(r"refs/tags/v?(\d+\.\d+\.\d+)", ref)
        if not m:
            continue
        ver = parse_semver(m.group(1))
        if ver and (best is None or ver > best[0]):
            best = (ver, rev)
    return best


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo_root", nargs="?", default=str(pathlib.Path(__file__).resolve().parent.parent))
    parser.add_argument("--offline", action="store_true", help="skip remote git ls-remote tag check")
    parser.add_argument("--timeout", type=int, default=5, help="upstream tag query timeout in seconds")
    parser.add_argument("--strict", action="store_true", help="exit 1 if vendored skip-ui is behind")
    args = parser.parse_args()

    root = pathlib.Path(args.repo_root).resolve()
    vendored_md = root / "Vendor/skip-ui/VENDORED.md"
    pkg_swift = root / "Package.swift"

    if not vendored_md.is_file() or (pkg_swift.is_file() and 'Vendor/skip-ui' not in pkg_swift.read_text(encoding="utf-8")):
        print("info [4-01]: skip-ui is not vendored locally; drift check skipped")
        return 0

    pinned_ver, pinned_rev = read_vendored_meta(vendored_md)
    if pinned_ver is None:
        print(f"WARN [4-01]: could not parse pinned skip-ui version from {vendored_md.relative_to(root)}")
        return 1 if args.strict else 0

    pins = read_resolved_pins(root / "Package.resolved")
    fuse_min = read_skip_fuse_ui_min(root)
    floors = read_vendored_floors(root)

    warnings: list[str] = []
    if "skip-ui" in pins:
        resolved_ui = parse_semver(pins["skip-ui"])
        if resolved_ui and resolved_ui != pinned_ver:
            warnings.append(f"Package.resolved skip-ui={pins['skip-ui']} != VENDORED.md {fmt_ver(pinned_ver)}")

    if fuse_min and pinned_ver < fuse_min:
        warnings.append(
            f"vendored skip-ui {fmt_ver(pinned_ver)} < skip-fuse-ui minimum {fmt_ver(fuse_min)} (SDK mismatch)"
        )

    for dep, floor in floors.items():
        if dep in pins:
            rv = parse_semver(pins[dep])
            if rv and rv < floor:
                warnings.append(f"Package.resolved {dep}={pins[dep]} < Vendor/skip-ui floor {fmt_ver(floor)}")

    offline = args.offline or os.environ.get("ARK_PREFLIGHT_OFFLINE") == "1"
    upstream_note = "upstream=skipped(offline)"
    if not offline:
        upstream = fetch_upstream_latest(timeout_s=args.timeout)
        if upstream is None:
            upstream_note = "upstream=unreachable(offline-ok)"
        else:
            up_ver, up_rev = upstream
            upstream_note = f"upstream={fmt_ver(up_ver)}({up_rev[:8]})"
            if pinned_ver < up_ver:
                warnings.append(
                    f"vendored skip-ui {fmt_ver(pinned_ver)} ({(pinned_rev or '?')[:8]}) is behind upstream "
                    f"{fmt_ver(up_ver)} ({up_rev[:8]})"
                )

    ctx_parts = [
        f"vendored={fmt_ver(pinned_ver)}",
        f"skip={pins.get('skip', '?')}",
        f"skip-fuse-ui={pins.get('skip-fuse-ui', '?')}",
    ]
    if fuse_min:
        ctx_parts.append(f"fuse-min={fmt_ver(fuse_min)}")
    ctx_parts.append(upstream_note)
    ctx = ", ".join(ctx_parts)

    if warnings:
        print(f"WARN [4-01]: skip-ui drift ({ctx}): " + "; ".join(warnings) + " — see Vendor/skip-ui/VENDORED.md")
        return 1 if args.strict else 0

    print(f"ok [4-01]: vendored skip-ui current ({ctx})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
