import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { mapDylibPath, patchBinary } from "./patch-binary.mjs";

function makeMinimalMachO({ platform = 1, dylibs = [] }) {
  const commands = [];

  // LC_BUILD_VERSION (0x32), size 24
  const bv = Buffer.alloc(24);
  bv.writeUInt32LE(0x32, 0);
  bv.writeUInt32LE(24, 4);
  bv.writeUInt32LE(platform, 8);
  bv.writeUInt32LE((11 << 16), 12);
  bv.writeUInt32LE((27 << 16), 16);
  bv.writeUInt32LE(0, 20);
  commands.push(bv);

  for (const name of dylibs) {
    const str = Buffer.from(`${name}\0`, "utf8");
    const cmdSize = Math.ceil((24 + str.length) / 8) * 8;
    const cmd = Buffer.alloc(cmdSize);
    cmd.writeUInt32LE(0xc, 0); // LC_LOAD_DYLIB
    cmd.writeUInt32LE(cmdSize, 4);
    cmd.writeUInt32LE(24, 8);
    cmd.writeUInt32LE(2, 12);
    cmd.writeUInt32LE(0x00400000, 16); // current version 64.0.0
    cmd.writeUInt32LE(0x00400000, 20); // compat version 64.0.0
    str.copy(cmd, 24);
    commands.push(cmd);
  }

  const sizeofcmds = commands.reduce((sum, buf) => sum + buf.length, 0);
  const header = Buffer.alloc(32);
  header.writeUInt32LE(0xfeedfacf, 0);
  header.writeUInt32LE(0x0100000c, 4); // CPU_TYPE_ARM64
  header.writeUInt32LE(0, 8);
  header.writeUInt32LE(2, 12); // MH_EXECUTE
  header.writeUInt32LE(commands.length, 16);
  header.writeUInt32LE(sizeofcmds, 20);

  return Buffer.concat([header, ...commands]);
}

test("mapDylibPath maps macOS frameworks, iOS unversioned frameworks, and rejects unknown libs", () => {
  assert.deepEqual(mapDylibPath("/usr/lib/libSystem.B.dylib"), {
    path: "@executable_path/s.dylib",
    isShim: true,
  });
  assert.deepEqual(
    mapDylibPath("/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation"),
    {
      path: "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
      isShim: false,
    }
  );
  assert.deepEqual(mapDylibPath("/usr/lib/libobjc.A.dylib"), {
    path: "/usr/lib/libobjc.A.dylib",
    isShim: false,
  });
  assert.throws(
    () => mapDylibPath("/System/Library/Frameworks/Metal.framework/Versions/A/Metal"),
    /unrecognized dylib dependency/
  );
});

test("patchBinary rewrites LC_BUILD_VERSION and dylib paths in place without duplicates", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "grok-patch-test-"));
  const file = path.join(dir, "grok");
  try {
    const macho = makeMinimalMachO({
      platform: 1,
      dylibs: [
        "/usr/lib/libSystem.B.dylib",
        "/System/Library/Frameworks/Security.framework/Versions/A/Security",
        "/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics",
        "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit",
        "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
        "/usr/lib/libobjc.A.dylib",
      ],
    });
    fs.writeFileSync(file, macho);

    const summary = patchBinary(file, "15.0");
    assert.deepEqual(summary, { buildVersions: 1, shimmedCount: 4, unversionedCount: 1 });

    const out = fs.readFileSync(file);
    assert.equal(out.length, macho.length);
    assert.equal(out.readUInt32LE(32 + 8), 2); // PLATFORM_IOS
    assert.equal(out.readUInt32LE(32 + 12), 15 << 16); // minos 15.0

    // Verify shimmed dylib versions were reset to 1.0.0.
    const firstDylibOff = 32 + 24;
    assert.equal(out.readUInt32LE(firstDylibOff + 16), 0x00010000);
    assert.equal(out.readUInt32LE(firstDylibOff + 20), 0x00010000);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("patchBinary rejects already-iOS binaries and unknown dylibs", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "grok-patch-test-"));
  const file = path.join(dir, "grok");
  try {
    fs.writeFileSync(file, makeMinimalMachO({ platform: 2, dylibs: ["/usr/lib/libSystem.B.dylib"] }));
    assert.throws(() => patchBinary(file, "15.0"), /expected PLATFORM_MACOS/);

    fs.writeFileSync(
      file,
      makeMinimalMachO({
        platform: 1,
        dylibs: ["/usr/lib/libSystem.B.dylib", "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"],
      })
    );
    assert.throws(() => patchBinary(file, "15.0"), /unrecognized dylib dependency/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
