#!/usr/bin/env node
/**
 * Retarget a macOS arm64 Mach-O executable to iOS in place.
 *
 * - Rewrites LC_BUILD_VERSION from PLATFORM_MACOS (1) to PLATFORM_IOS (2) with
 *   the configured MIN_IOS deployment target.
 * - Redirects libSystem and macOS-only frameworks to unique @executable_path/
 *   shim dylibs (avoiding duplicate LC_LOAD_DYLIB entries rejected by dyld)
 *   and resets their recorded compatibility/current versions to 1.0.0.
 * - Strips macOS /Versions/<X>/ segments from iOS-native frameworks
 *   (CoreFoundation, Foundation, SystemConfiguration).
 * - Fails loudly on any unrecognized LC_LOAD_DYLIB so upstream dependency
 *   additions are caught before packaging.
 */

import fs from "node:fs";

export const SHIM_MAP = new Map([
  ["/usr/lib/libSystem.B.dylib", "@executable_path/s.dylib"],
  ["/System/Library/Frameworks/Security.framework/Versions/A/Security", "@executable_path/s-sec.dylib"],
  ["/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics", "@executable_path/s-cg.dylib"],
  ["/System/Library/Frameworks/CoreServices.framework/Versions/A/CoreServices", "@executable_path/s-cs.dylib"],
  ["/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", "@executable_path/s-io.dylib"],
  ["/System/Library/Frameworks/AudioUnit.framework/Versions/A/AudioUnit", "@executable_path/s-au.dylib"],
  ["/System/Library/Frameworks/CoreAudio.framework/Versions/A/CoreAudio", "@executable_path/s-ca.dylib"],
  ["/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit", "@executable_path/s-ak.dylib"],
  ["/System/Library/Frameworks/AppKit.framework/Versions/A/AppKit", "@executable_path/s-ak.dylib"],
]);

const IOS_UNVERSIONED_FRAMEWORKS = new Set([
  "CoreFoundation",
  "Foundation",
  "SystemConfiguration",
]);

const PASSTHROUGH_LIBS = new Set([
  "/usr/lib/libobjc.A.dylib",
  "/usr/lib/libiconv.2.dylib",
  "/usr/lib/libz.1.dylib",
  "/usr/lib/libc++.1.dylib",
  "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
  "/System/Library/Frameworks/Foundation.framework/Foundation",
  "/System/Library/Frameworks/SystemConfiguration.framework/SystemConfiguration",
]);

export function mapDylibPath(original) {
  const shimmed = SHIM_MAP.get(original);
  if (shimmed) {
    return { path: shimmed, isShim: true };
  }
  if (PASSTHROUGH_LIBS.has(original)) {
    return { path: original, isShim: false };
  }
  const match = original.match(
    /^\/System\/Library\/Frameworks\/([A-Za-z0-9_]+)\.framework\/Versions\/[A-Za-z0-9_]+\/\1$/
  );
  if (match && IOS_UNVERSIONED_FRAMEWORKS.has(match[1])) {
    return {
      path: `/System/Library/Frameworks/${match[1]}.framework/${match[1]}`,
      isShim: false,
    };
  }
  throw new Error(`unrecognized dylib dependency: ${original}`);
}

function encodeVersion(version) {
  const parts = version.split(".").map(Number);
  if (parts.length !== 2 || parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) {
    throw new Error(`invalid iOS version: ${version}`);
  }
  return (parts[0] << 16) | (parts[1] << 8);
}

export function patchBinary(binaryPath, minimumIOS) {
  const encodedMinimum = encodeVersion(minimumIOS);
  const fd = fs.openSync(binaryPath, "r+");
  try {
    const fileSize = fs.fstatSync(fd).size;

    const read = (length, position) => {
      const buffer = Buffer.alloc(length);
      if (fs.readSync(fd, buffer, 0, length, position) !== length) {
        throw new Error(`short read at ${position}`);
      }
      return buffer;
    };

    const writeChecked = (position, before, after) => {
      if (before.length !== after.length) {
        throw new Error("in-place replacement changed size");
      }
      if (!read(before.length, position).equals(before)) {
        throw new Error(`unexpected bytes at ${position}`);
      }
      if (fs.writeSync(fd, after, 0, after.length, position) !== after.length) {
        throw new Error(`short write at ${position}`);
      }
      if (!read(after.length, position).equals(after)) {
        throw new Error(`write verification failed at ${position}`);
      }
    };

    const header = read(32, 0);
    if (header.readUInt32LE(0) !== 0xfeedfacf) {
      throw new Error("input is not a 64-bit little-endian Mach-O");
    }
    const cputype = header.readUInt32LE(4);
    if (cputype !== 0x0100000c) {
      throw new Error(`expected arm64 Mach-O (0x0100000c), got 0x${cputype.toString(16)}`);
    }

    const ncmds = header.readUInt32LE(16);
    let commandOffset = 32;
    let buildVersions = 0;
    let shimmedCount = 0;
    let unversionedCount = 0;
    const seenOutputs = new Set();

    for (let i = 0; i < ncmds; i++) {
      const head = read(8, commandOffset);
      const commandID = head.readUInt32LE(0);
      const commandSize = head.readUInt32LE(4);
      if (commandSize < 8 || commandOffset + commandSize > fileSize) {
        throw new Error(`invalid load command #${i} at ${commandOffset}`);
      }
      const command = read(commandSize, commandOffset);

      if (commandID === 0x32) {
        // LC_BUILD_VERSION
        const platform = command.readUInt32LE(8);
        if (platform !== 1) {
          throw new Error(`expected PLATFORM_MACOS (1), got ${platform}`);
        }
        const changed = Buffer.from(command);
        changed.writeUInt32LE(2, 8); // PLATFORM_IOS
        changed.writeUInt32LE(encodedMinimum, 12);
        writeChecked(commandOffset, command, changed);
        buildVersions++;
      } else if (commandID === 0xc || commandID === 0x80000018) {
        // LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB
        const nameOffset = command.readUInt32LE(8);
        if (nameOffset < 24 || nameOffset >= commandSize) {
          throw new Error(`invalid dylib name offset ${nameOffset} in command #${i}`);
        }
        const end = command.indexOf(0, nameOffset);
        if (end < 0) {
          throw new Error(`unterminated dylib name in command #${i}`);
        }
        const original = command.subarray(nameOffset, end).toString("utf8");
        const { path: replacement, isShim } = mapDylibPath(original);
        if (seenOutputs.has(replacement)) {
          throw new Error(`duplicate target dylib '${replacement}' from '${original}'`);
        }
        seenOutputs.add(replacement);

        if (replacement !== original) {
          const encoded = Buffer.from(`${replacement}\0`, "utf8");
          if (encoded.length > commandSize - nameOffset) {
            throw new Error(
              `replacement '${replacement}' (${encoded.length}B) does not fit load command for '${original}' (${commandSize - nameOffset}B)`
            );
          }
          const changed = Buffer.from(command);
          if (isShim) {
            // Match the shim dylib's 1.0.0 current/compatibility version.
            changed.writeUInt32LE(0x00010000, 16);
            changed.writeUInt32LE(0x00010000, 20);
          }
          changed.fill(0, nameOffset);
          encoded.copy(changed, nameOffset);
          writeChecked(commandOffset, command, changed);
          if (isShim) {
            shimmedCount++;
          } else {
            unversionedCount++;
          }
        }
      }

      commandOffset += commandSize;
    }

    if (buildVersions !== 1) {
      throw new Error(`expected 1 LC_BUILD_VERSION, found ${buildVersions}`);
    }
    if (shimmedCount < 1) {
      throw new Error("expected at least one library redirected to a shim dylib");
    }

    return { buildVersions, shimmedCount, unversionedCount };
  } finally {
    fs.closeSync(fd);
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [binaryPath, minimumIOS] = process.argv.slice(2);
  if (!binaryPath || !minimumIOS) {
    console.error("usage: patch-binary.mjs <binary> <min-ios>");
    process.exit(64);
  }
  const summary = patchBinary(binaryPath, minimumIOS);
  console.log(
    `patched Mach-O: platform=IOS minos=${minimumIOS}, shimmed=${summary.shimmedCount}, unversioned=${summary.unversionedCount}`
  );
}
