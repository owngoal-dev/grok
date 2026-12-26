[Grok Build](https://x.ai/cli) — SpaceXAI's terminal coding agent — packaged for iOS on custom firmware and installed as `grok`.

## Which one do I download?

The architecture field names the **bootstrap layout, not the CPU**. Both packages carry the same arm64 binary.

| your bootstrap | download |
| -------------- | -------- |
| rootless (Dopamine, palera1n rootless) | `@PACKAGE_ID@_@VERSION@_iphoneos-arm64.deb` |
| roothide (RootHide Dopamine) | `@PACKAGE_ID@_@VERSION@_iphoneos-arm64e.deb` |

Not sure? Ask the device: `dpkg --print-architecture`.

Requires **iOS @MIN_IOS_MAJOR@ or later** and a bootstrap that provides a shell. Or add the [OwnGoal Studio repository](https://github.com/owngoal-dev/owngoal-packages) and let your package manager pick.

## Usage

Run `grok` in a terminal on device. Authenticate with an xAI API key or the browser login (`uiopen` opens the URL).

## About this build

Upstream `@UPSTREAM_PACKAGE@@@UPSTREAM_VERSION@`, retargeted to iOS with an in-place Mach-O platform rewrite, an iOS compatibility shim (`s.dylib`), and a libroot-aware Mach-O launcher. Every imported symbol is verified against the iOS SDK and shim before packaging.

Verify your download against `SHA256SUMS`.

**Full changelog**: https://github.com/owngoal-dev/grok/commits/@TAG@
