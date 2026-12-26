#!/usr/bin/env python3
"""Verify that every imported symbol in the patched iOS binary resolves cleanly
against either the built @executable_path/s*.dylib shims or the iOS SDK at
MIN_IOS.

This catches any newly introduced macOS-only symbol in future upstream releases
before a broken package can be built or published.
"""

from collections import defaultdict
import os
import re
import subprocess
import sys
import tempfile


LINK_FLAGS = {
    "CoreFoundation": ["-framework", "CoreFoundation"],
    "Foundation": ["-framework", "Foundation"],
    "SystemConfiguration": ["-framework", "SystemConfiguration"],
    "libobjc": ["-lobjc"],
    "libz": ["-lz"],
    "libiconv": ["-liconv"],
    "libc++": ["-lc++"],
}


def parse_imports(binary_path):
    output = subprocess.check_output(["dyld_info", "-imports", binary_path], text=True)
    by_lib = defaultdict(set)
    for line in output.splitlines():
        match = re.match(r"\s*(\S+)\s+\(from\s+([^)]+)\)", line)
        if match:
            symbol, library = match.groups()
            by_lib[library].add(symbol)
    return by_lib


def verify_link(sdk, min_ios, lib_name, symbols, extra_flags):
    lines = []
    ptrs = []
    for index, symbol in enumerate(sorted(symbols)):
        if symbol == "dyld_stub_binder":
            continue
        cname = f"sym_{index}"
        lines.append(f'extern char {cname} __asm("{symbol}");')
        ptrs.append(f"&{cname}")
    if not ptrs:
        return []
    source = "\n".join(lines) + "\nvoid *const refs[] = {\n" + ",\n".join(ptrs) + "\n};\n"
    with tempfile.TemporaryDirectory(prefix="grok-symcheck-") as scratch:
        c_path = os.path.join(scratch, "check.c")
        out_path = os.path.join(scratch, "check.dylib")
        with open(c_path, "w", encoding="utf-8") as handle:
            handle.write(source)
        cmd = [
            "xcrun",
            "clang",
            "-target",
            f"arm64-apple-ios{min_ios}",
            "-isysroot",
            sdk,
            "-dynamiclib",
            c_path,
            "-o",
            out_path,
        ] + extra_flags
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode == 0:
            return []
        missing = sorted(set(re.findall(r'"([^"]+)", referenced from:', result.stderr)))
        if not missing:
            raise RuntimeError(f"link check for {lib_name} failed:\n{result.stderr}")
        return missing


def main():
    if len(sys.argv) != 4:
        print(f"usage: {sys.argv[0]} <patched-binary> <payload-dir> <min-ios>", file=sys.stderr)
        sys.exit(64)

    binary_path, payload_dir, min_ios = sys.argv[1:4]
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    by_lib = parse_imports(binary_path)
    if not by_lib:
        raise RuntimeError("dyld_info reported no imports")

    failures = []
    total_symbols = 0
    for lib_name in sorted(by_lib):
        symbols = by_lib[lib_name]
        total_symbols += len(symbols)
        shim_candidate = os.path.join(payload_dir, f"{lib_name}.dylib")
        if os.path.isfile(shim_candidate):
            extra = [shim_candidate, f"-L{payload_dir}"]
        elif lib_name in LINK_FLAGS:
            extra = LINK_FLAGS[lib_name]
        else:
            failures.append((lib_name, sorted(symbols)))
            continue
        missing = verify_link(sdk, min_ios, lib_name, symbols, extra)
        if missing:
            failures.append((lib_name, missing))

    if failures:
        print("error: unresolved iOS imports detected:", file=sys.stderr)
        for lib_name, missing in failures:
            print(f"  [{lib_name}] ({len(missing)} missing):", file=sys.stderr)
            for sym in missing:
                print(f"    {sym}", file=sys.stderr)
        sys.exit(65)

    print(f"verified {total_symbols} imports across {len(by_lib)} libraries for arm64-apple-ios{min_ios}")


if __name__ == "__main__":
    main()
