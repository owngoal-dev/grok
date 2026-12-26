# grok

[Grok Build](https://x.ai/cli) — SpaceXAI's terminal coding agent — packaged
for iOS on custom firmware and installed as `grok`. One arm64 build, packaged
for both **roothide** and **rootless** bootstraps.

## Install

From the [OwnGoal Studio repository](https://github.com/owngoal-dev/owngoal-packages),
or grab the `.deb` for your bootstrap from
[Releases](../../releases) and `dpkg -i` it:

| bootstrap | package architecture |
| --------- | -------------------- |
| rootless  | `iphoneos-arm64`     |
| roothide  | `iphoneos-arm64e`    |

The architecture field names the **bootstrap layout**, not the CPU — both
packages carry the same arm64 binary. If you are unsure which you have, ask the
device: `dpkg --print-architecture`.

Requires iOS 15 or later and a bootstrap that provides a shell. Then run `grok`
in a terminal on device.

## What this repository is

Packaging, not a fork. No upstream binaries or application source are checked
in here: the build fetches the integrity-pinned `@xai-official/grok-darwin-arm64`
release from npm, retargets the Mach-O executable to iOS in place, compiles a
minimal Objective-C/C compatibility shim (`shim/compat.m` → `s.dylib`) for macOS-only
desktop symbols, verifies every imported symbol against the iOS SDK and shim,
and wraps the payload in a bootstrap-aware Mach-O launcher.

## Build it yourself

Needs macOS with Xcode, Node.js, Python 3, plus `ldid` and `dpkg`
(`brew install ldid dpkg`).

```sh
make check     # scripts, config, patcher tests, skill policy
make debs      # both packages + SHA256SUMS, into build/Packages
```

To install on an attached device over USB:

```sh
iproxy 4422:2222 &
make install
```

`make help` lists the rest.

## Upstream tracking

The daily workflow checks `@xai-official/grok@latest` on npm, resolves the
matching `@xai-official/grok-darwin-arm64` tarball and SHA-512 integrity,
validates the full iOS retargeting, symbol-resolution check, and dual-layout
`.deb` build in a temporary tree, and publishes a new Release only when every
check passes.

## Credits

Grok Build is by SpaceXAI, Apache-2.0. This repository only packages it; the
iOS shim and packaging scripts are MIT.
