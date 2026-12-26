#!/usr/bin/env bash
#
# Download, integrity-verify, and decompress the pinned upstream npm binary
# package (@xai-official/grok-darwin-arm64). Idempotent via .stamp.

set -Eeuo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../configuration/upstream.env
source "$root/configuration/upstream.env"

: "${UPSTREAM_PACKAGE:?}"
: "${UPSTREAM_VERSION:?}"
: "${UPSTREAM_INTEGRITY:?}"
: "${PROGRAM:?}"

for tool in npm node tar; do
    command -v "$tool" >/dev/null || { echo "error: $tool is required" >&2; exit 69; }
done

download="$root/build/downloads/$UPSTREAM_VERSION"
upstream_dir="$root/build/upstream"
stamp="$UPSTREAM_PACKAGE@$UPSTREAM_VERSION $UPSTREAM_INTEGRITY"

if [[ -f "$upstream_dir/.stamp" && "$(cat "$upstream_dir/.stamp")" == "$stamp" && -x "$upstream_dir/bin/$PROGRAM" ]]; then
    echo "upstream $UPSTREAM_VERSION is already fetched"
    exit 0
fi

mkdir -p "$download"
metadata="$(npm pack "$UPSTREAM_PACKAGE@$UPSTREAM_VERSION" --pack-destination "$download" --json)"
archive="$(node -e 'const x=JSON.parse(process.argv[1])[0]; process.stdout.write(x.filename)' "$metadata")"
integrity="$(node -e 'const x=JSON.parse(process.argv[1])[0]; process.stdout.write(x.integrity)' "$metadata")"
[[ "$integrity" == "$UPSTREAM_INTEGRITY" ]] || {
    echo "error: npm integrity mismatch: got $integrity, expected $UPSTREAM_INTEGRITY" >&2
    exit 65
}

rm -rf -- "$upstream_dir"
mkdir -p "$upstream_dir/bin"
tar -xzf "$download/$archive" -C "$upstream_dir"

actual_version="$(node -p 'require(process.argv[1]).version' "$upstream_dir/package/package.json")"
[[ "$actual_version" == "$UPSTREAM_VERSION" ]] || {
    echo "error: package version is $actual_version, expected $UPSTREAM_VERSION" >&2
    exit 65
}

if [[ -f "$upstream_dir/package/bin/$PROGRAM.br" ]]; then
    node -e '
        const fs = require("node:fs");
        const zlib = require("node:zlib");
        const src = process.argv[1];
        const dst = process.argv[2];
        fs.writeFileSync(dst, zlib.brotliDecompressSync(fs.readFileSync(src)));
        fs.chmodSync(dst, 0o755);
    ' "$upstream_dir/package/bin/$PROGRAM.br" "$upstream_dir/bin/$PROGRAM"
elif [[ -f "$upstream_dir/package/bin/$PROGRAM" ]]; then
    /usr/bin/ditto "$upstream_dir/package/bin/$PROGRAM" "$upstream_dir/bin/$PROGRAM"
    chmod 0755 "$upstream_dir/bin/$PROGRAM"
else
    echo "error: native package has neither bin/$PROGRAM.br nor bin/$PROGRAM" >&2
    exit 65
fi

printf '%s\n' "$stamp" >"$upstream_dir/.stamp"
echo "fetched $UPSTREAM_PACKAGE@$UPSTREAM_VERSION"
