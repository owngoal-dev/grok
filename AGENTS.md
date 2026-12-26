# grok — Agent Notes

[Grok Build](https://x.ai/cli) — SpaceXAI's terminal coding agent — packaged
for iOS 15+ on custom firmware and installed as `grok`, for both **roothide**
and **rootless** bootstraps.

Upstream stopped syncing public source to `xai-org/grok-build` after `1.0.45`
while continuing to publish native arm64 releases on npm under
`@xai-official/grok-darwin-arm64`. This repository holds **no upstream binary
or application source**. It fetches the integrity-pinned npm package,
decompresses `bin/grok.br`, retargets the Mach-O to iOS in place, compiles the
iOS compatibility shim (`s.dylib` and its unique forwarding aliases), verifies
every imported symbol against the iOS SDK and shim, and packages both layouts.

## Hard rules

- **Treat the npm SHA-512 integrity as the pinned upstream input.** Never
  commit upstream binaries. Update `UPSTREAM_VERSION` and `UPSTREAM_INTEGRITY`
  through `make follow-upstream`, which validates the full build and both `.deb`
  packages in a scratch tree before changing the pin.
- **Generic, structural Mach-O retargeting only.** Never hardcode binary
  offsets or per-version symbol tables. `scripts/patch-binary.mjs` rewrites
  `LC_BUILD_VERSION` and `LC_LOAD_DYLIB` structurally and fails loudly on any
  unrecognized library dependency. `scripts/verify-imports.py` link-checks every
  imported symbol against `arm64-apple-ios$MIN_IOS` and the built shim before
  packaging.
- **No duplicate `LC_LOAD_DYLIB` paths.** Apple's dyld rejects executables that
  link the same dylib path twice. Keep `libSystem.B.dylib` mapped to
  `@executable_path/s.dylib` and map each redirected macOS framework to its own
  unique `@executable_path/s-*.dylib` re-exporting `s.dylib`, with
  `compatibility_version` / `current_version` reset to `1.0.0`.
- **One arm64 binary backs both packages.** arm64 runs on every arm64e device
  and the reverse is not true. The two `.deb` architectures name a *bootstrap
  layout*, not a CPU: `iphoneos-arm64` is rootless, `iphoneos-arm64e` is
  roothide. Never build an arm64e slice for the "arm64e" package.
- **Versions live in `configuration/version.txt` only.** `X.Y.Z` tracks
  upstream's npm version; `X.Y.Z-N` is a packaging-only respin.
- **`CLAUDE.md` is a symlink to `AGENTS.md`**, never a file of its own. One
  set of notes, two names; `make check` enforces it.
- **Review for sensitive information before anything is uploaded or
  published.** Inspect the diff and staged package tree for credentials, private
  keys, home or scratch paths, device identifiers and addresses before pushing
  or tagging.
- **Published packages come from CI workflows only.** Local `make debs` proves a
  build and supports `make install` on a device, but a `.deb` built locally is
  never uploaded to a GitHub Release.

## Compatibility shim (`shim/compat.m`)

`s.dylib` is compiled for `arm64-apple-ios$MIN_IOS` and re-exports iOS
`libSystem.tbd`, `Security.framework`, and `CoreGraphics.framework`. It provides
safe iOS implementations for the macOS-only C APIs and AppKit Objective-C
classes referenced by Grok's optional desktop subsystems:

- **AppKit Objective-C classes**: lightweight `NSWorkspace`,
  `NSWorkspaceOpenConfiguration`, `NSRunningApplication`, `NSPasteboard`, and
  `NSPasteboardItem` stubs prevent `objc2-app-kit` class-lookup panics (such as
  during `grok login --device-code` browser checks or pasteboard fallback) and
  return benign failure values so CLI/OSC 52 paths continue cleanly.

- **libSystem**: `dlopen` rewrites macOS `/Versions/<X>/` framework paths to
  unversioned iOS paths and redirects shimmed macOS-only framework lookups to
  `RTLD_DEFAULT`.
- **Security**: `SecTrustSettingsCopyCertificates` /
  `SecTrustSettingsCopyTrustSettings` return `errSecNoTrustSettings` (`-25263`)
  so TLS falls back cleanly to iOS trust anchors and `SSL_CERT_FILE`;
  `SessionGetInfo` reports a non-GUI session.
- **CoreGraphics**: macOS display/HID state queries (`CGMainDisplayID`,
  `CGDisplayCopyDisplayMode`, `CGDisplayModeGetRefreshRate`,
  `CGDisplayModeRelease`, `CGEventSourceFlagsState`) return safe defaults.
- **CoreServices**: `FSEventStream*` / `FSEvents*` return a benign dummy stream
  so config/workspace watchers do not abort startup.
- **IOKit**: power-assertion and sleep-notification calls (`IOPMAssertion*`,
  `IORegisterForSystemPower`, `IONotificationPort*`, `IOServiceClose`, etc.)
  succeed or report unavailable without crashing.
- **AudioUnit & CoreAudio HAL**: voice capture symbols report unsupported so
  the TUI remains unaffected.

## RootHide signing and launcher checks

RootHide's official Developer README requires both
`com.apple.private.security.storage.AppBundles` and
`com.apple.private.security.storage.AppDataContainers`, in addition to
`platform-application`, `com.apple.private.security.no-sandbox`, and
`com.apple.private.security.container-required = false`. Keep these in both the
launcher and payload signatures and verify the extracted entitlements after
packaging.

For payloads that do not use vroot, the Mach-O launcher
(`packaging/grok.launcher.c`) resolves the physical bootstrap root via:
1. Compile-time `OG_STATIC_PREFIX` (`/var/jb` on rootless).
2. `@executable_path/../lib/libroot.dylib` (`libroot_get_jbroot_prefix`) on
   RootHide installations that ship `libroot`.
3. `_NSGetExecutablePath` + `realpath`, stripping `/usr/bin/grok`, so RootHide
   environments without `libroot.dylib` still resolve the physical jbroot
   reliably.

The launcher exports physical `PATH`, `SHELL`, `GROK_SHELL`, `SSL_CERT_FILE`,
`BROWSER`, `GROK_MANAGED_CONFIG`, `GROK_SANDBOX=off`,
`GROK_CLIPBOARD_NO_NATIVE_READ=1`, normalizes `TERM_PROGRAM=iGhostVT|iGhostty`
to `ghostty`, forces `GROK_DISABLE_AUTOUPDATER=1` / `GROK_AUTO_UPDATE=0`, and
intercepts `grok update` to direct users to their package manager. `execv` in a
Mach-O launcher is intentional: a shell script breaks direct execution from
fish on RootHide because the kernel cannot resolve `/bin/sh`.

Ship desktop-only bundled skill names in
`packaging/etc/grok/managed_config.toml` under `[skills] ignore` and
`disabled`, and keep `scripts/check-skill-policy.sh` enforced in `make check`
and `scripts/package-deb.sh`.

## Layout

```
configuration/upstream.env   pinned npm package, version, SHA-512 integrity, MIN_IOS
configuration/version.txt    package version
shim/compat.m                iOS compatibility shim compiled to s.dylib
packaging/DEBIAN/control     control template (@PLACEHOLDER@ substituted)
packaging/etc/grok/managed_config.toml  system defaults (vendor scans off, desktop bundles ignored)
packaging/grok.entitlements  entitlements signed onto launcher and payload
packaging/grok.launcher.c    Mach-O /usr/bin/grok → libexec/grok/grok
scripts/fetch-upstream.sh    npm pack + SHA-512 verification + brotli decompress
scripts/patch-binary.mjs     in-place Mach-O platform + dylib path rewriter
scripts/test-patch-binary.mjs  unit tests for patch-binary.mjs
scripts/verify-imports.py    full arm64-apple-ios$MIN_IOS symbol link verifier
scripts/build-ios.sh         patch binary + compile s*.dylib + verify all imports
scripts/package-deb.sh       stage + ldid + dpkg-deb + verify
scripts/follow-upstream.sh   validate newer npm stable release before repinning
scripts/install-device.sh    install over SSH and smoke-test (dev only)
build/                       generated; not source
```

## Build & verify

- `make check` — shell syntax, patcher unit tests, config sanity, entitlements,
  depiction JSON, release notes, and skill policy
- `make fetch` — download, verify SHA-512 integrity, and decompress upstream
- `make build` — retarget Mach-O to iOS, compile `s.dylib` + aliases, link-check
  every imported symbol
- `make debs` — both packages plus `SHA256SUMS`; what CI releases
- `make follow-upstream` — check `@xai-official/grok@latest`, resolve the
  matching `@xai-official/grok-darwin-arm64` version, validate a full `make check
  debs` in a scratch tree, and update the pin only if green

## Upstream tracking & release contract

Follow `@xai-official/grok@latest` (not `@xai-official/grok-darwin-arm64@latest`,
whose dist-tag may lag) and resolve `@xai-official/grok-darwin-arm64@<version>`.
A tag pushed with a workflow's built-in GitHub token does not reliably start a
second release workflow; `follow-upstream.yml` publishes its verified artifacts
directly and retains an idempotent recovery path for a tag without a Release
after verifying `tag^{commit} == HEAD`.

Same owngoal-packages contract: non-draft, non-prerelease tag `vX.Y.Z`; assets
ending in `iphoneos-arm64.deb` / `iphoneos-arm64e.deb`; `SHA256SUMS` of bare
names.
