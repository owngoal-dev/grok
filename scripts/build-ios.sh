#!/usr/bin/env bash
#
# Retarget the fetched macOS arm64 Grok Build binary to iOS, compile the C
# compatibility shim (s.dylib + unique forwarding aliases), and verify that
# every imported symbol resolves cleanly for arm64-apple-ios$MIN_IOS.

set -Eeuo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../configuration/upstream.env
source "$root/configuration/upstream.env"

: "${UPSTREAM_VERSION:?}"
: "${PROGRAM:?}"
: "${MIN_IOS:?}"
: "${ARCH:?}"

for tool in xcrun node python3 ldid otool vtool lipo dyld_info nm; do
    command -v "$tool" >/dev/null || { echo "error: $tool is required" >&2; exit 69; }
done

upstream_dir="$root/build/upstream"
payload="$root/build/payload"
[[ -x "$upstream_dir/bin/$PROGRAM" ]] || { echo "error: run scripts/fetch-upstream.sh first" >&2; exit 66; }

rm -rf -- "$payload"
mkdir -p "$payload"
/usr/bin/ditto "$upstream_dir/bin/$PROGRAM" "$payload/$PROGRAM"
if [[ -f "$upstream_dir/package/THIRD_PARTY_NOTICES.md" ]]; then
    /usr/bin/ditto "$upstream_dir/package/THIRD_PARTY_NOTICES.md" "$payload/THIRD_PARTY_NOTICES.md"
fi
if [[ -f "$upstream_dir/package/README.md" ]]; then
    /usr/bin/ditto "$upstream_dir/package/README.md" "$payload/UPSTREAM-README.md"
fi
(cd "$upstream_dir/bin" && shasum -a 256 "$PROGRAM") >"$payload/UPSTREAM-SHA256"

node "$root/scripts/patch-binary.mjs" "$payload/$PROGRAM" "$MIN_IOS"

sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun clang -target "$ARCH-apple-ios$MIN_IOS" -isysroot "$sdk" -dynamiclib -Os -Wall -Wextra \
    "$root/shim/compat.m" \
    -framework Foundation -framework CoreFoundation -lobjc \
    -Wl,-install_name,@executable_path/s.dylib \
    -Wl,-compatibility_version,1.0 -Wl,-current_version,1.0 \
    -Wl,-reexport_library,"$sdk/usr/lib/libSystem.tbd" \
    -Wl,-reexport_framework,Security \
    -Wl,-reexport_framework,CoreGraphics \
    -o "$payload/s.dylib"

# Build unique forwarding aliases for each redirected macOS framework so
# LC_LOAD_DYLIB never carries duplicate paths (which dyld rejects).
shim_aliases=()
while IFS= read -r dylib_path; do
    case "$dylib_path" in
    @executable_path/s.dylib) ;;
    @executable_path/s-*.dylib)
        alias_name="${dylib_path#@executable_path/}"
        alias_name="${alias_name%.dylib}"
        shim_aliases+=("$alias_name")
        ;;
    esac
done < <(otool -L "$payload/$PROGRAM" | awk 'NR>1 {print $1}')

for alias in "${shim_aliases[@]}"; do
    xcrun clang -target "$ARCH-apple-ios$MIN_IOS" -isysroot "$sdk" -dynamiclib -Os \
        -x c /dev/null \
        -Wl,-install_name,"@executable_path/${alias}.dylib" \
        -Wl,-compatibility_version,1.0 -Wl,-current_version,1.0 \
        -Wl,-reexport_library,"$payload/s.dylib" \
        -o "$payload/${alias}.dylib"
done

chmod 0755 "$payload/$PROGRAM" "$payload"/*.dylib

# Ad-hoc sign before dyld_info inspection so LC_CODE_SIGNATURE is valid.
ldid -S"$root/packaging/${PROGRAM}.entitlements" -Cadhoc "$payload/$PROGRAM"
for library in "$payload"/*.dylib; do
    ldid -S -Cadhoc "$library"
done

grep -qE '^ *platform (IOS|2)$' < <(vtool -show-build "$payload/$PROGRAM")
[[ "$(lipo -archs "$payload/$PROGRAM")" == "$ARCH" ]]
otool -L "$payload/$PROGRAM" | grep -q '@executable_path/s.dylib'
! otool -L "$payload/$PROGRAM" | grep -q '/Versions/'
nm -gU "$payload/s.dylib" | grep -q ' T _FSEventStreamCreate$'
nm -gU "$payload/s.dylib" | grep -q ' T _SecTrustSettingsCopyCertificates$'
nm -gU "$payload/s.dylib" | grep -q ' T _CGMainDisplayID$'
nm -gU "$payload/s.dylib" | grep -q ' T _IOPMAssertionCreateWithName$'
nm -gU "$payload/s.dylib" | grep -q ' T _AudioComponentFindNext$'
nm -gU "$payload/s.dylib" | grep -q ' T _AudioObjectGetPropertyData$'

python3 "$root/scripts/verify-imports.py" "$payload/$PROGRAM" "$payload" "$MIN_IOS"

echo "built Grok Build $UPSTREAM_VERSION iOS payload ($(du -sh "$payload" | cut -f1))"
