#!/usr/bin/env bash
#
# Validate a newer stable @xai-official/grok npm release before updating
# configuration/upstream.env and configuration/version.txt.
#
# Note: @xai-official/grok@latest carries the stable channel version; the
# platform binary package (@xai-official/grok-darwin-arm64) is resolved at that
# exact version rather than its own dist-tag.
#
#   scripts/follow-upstream.sh           # validate full iOS build and update pin
#   scripts/follow-upstream.sh --check   # exit 1 when a newer stable exists
#   scripts/follow-upstream.sh --dry-run # print candidate without changing pin

set -Eeuo pipefail

mode=apply
case "${1:-}" in
"") ;;
--check) mode=check ;;
--dry-run) mode=dry-run ;;
*)
    echo "usage: $0 [--check|--dry-run]" >&2
    exit 64
    ;;
esac

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../configuration/upstream.env
source "$root/configuration/upstream.env"

: "${UPSTREAM_PACKAGE:?}"
: "${UPSTREAM_VERSION:?}"
: "${UPSTREAM_INTEGRITY:?}"

for tool in npm node python3; do
    command -v "$tool" >/dev/null || { echo "error: $tool is required" >&2; exit 69; }
done

current_version="$(tr -d '[:space:]' <"$root/configuration/version.txt")"
current_upstream_version="${current_version%%-*}"

latest_version="$(npm view @xai-official/grok@latest version --json | node -e '
    const v = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
    if (typeof v !== "string" || !/^\d+\.\d+\.\d+$/.test(v))
        throw new Error(`@xai-official/grok@latest is not a stable X.Y.Z version: ${v}`);
    process.stdout.write(v);
')"

is_newer="$(node -e '
    const a = process.argv[1].split(".").map(Number);
    const b = process.argv[2].split(".").map(Number);
    for (let i = 0; i < 3; i++) {
        if (a[i] !== b[i]) { process.stdout.write(a[i] > b[i] ? "1" : "0"); process.exit(0); }
    }
    process.stdout.write("0");
' "$latest_version" "$current_upstream_version")"

if [[ "$is_newer" != "1" ]]; then
    echo "no newer stable release than $current_upstream_version (npm latest: $latest_version)"
    exit 0
fi

metadata="$(npm view "${UPSTREAM_PACKAGE}@${latest_version}" version dist.integrity --json)"
integrity="$(node -e '
    const m = JSON.parse(process.argv[1]);
    if (m.version !== process.argv[2])
        throw new Error(`version mismatch: got ${m.version}, expected ${process.argv[2]}`);
    const integrity = m["dist.integrity"];
    if (typeof integrity !== "string" || !/^sha512-[A-Za-z0-9+/]{86}==$/.test(integrity))
        throw new Error(`invalid SHA-512 integrity: ${integrity}`);
    process.stdout.write(integrity);
' "$metadata" "$latest_version")"

echo "candidate: ${UPSTREAM_PACKAGE}@${latest_version}"
if [[ "$mode" == "check" ]]; then
    exit 1
fi
if [[ "$mode" == "dry-run" ]]; then
    echo "dry-run: would pin $latest_version ($integrity)"
    exit 0
fi

candidate_root="$(mktemp -d "${TMPDIR:-/tmp}/grok-upstream.XXXXXX")"
trap 'rm -rf -- "$candidate_root"' EXIT
cp -R "$root/configuration" "$root/scripts" "$root/packaging" "$root/shim" "$root/docs" "$root/makefile" "$root/AGENTS.md" "$candidate_root/"
ln -s AGENTS.md "$candidate_root/CLAUDE.md"

python3 - "$candidate_root" "$latest_version" "$integrity" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
path = root / "configuration/upstream.env"
replacements = {"UPSTREAM_VERSION": sys.argv[2], "UPSTREAM_INTEGRITY": sys.argv[3]}
lines = path.read_text().splitlines()
for key, value in replacements.items():
    matches = [index for index, line in enumerate(lines) if line.startswith(key + "=")]
    if len(matches) != 1:
        raise SystemExit(f"expected exactly one {key}")
    lines[matches[0]] = f"{key}={value}"
path.write_text("\n".join(lines) + "\n")
(root / "configuration/version.txt").write_text(sys.argv[2] + "\n")
PY

# Full validation: check, fetch, Mach-O patch, shim compile, symbol link check,
# and dual-layout .deb packaging must all pass before mutating the pin.
make -C "$candidate_root" check debs

cp "$candidate_root/configuration/upstream.env" "$root/configuration/upstream.env"
cp "$candidate_root/configuration/version.txt" "$root/configuration/version.txt"
echo "validated and pinned Grok Build $latest_version"
