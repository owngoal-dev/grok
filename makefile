# grok — Grok Build packaged for iOS on custom firmware.
#
# Every step is a script under scripts/ so GitHub Actions and a local checkout
# run the same code. One arm64 binary backs both bootstrap layouts.

SHELL := /bin/bash
ROOT_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))

CONFIG_DIR := $(ROOT_DIR)/configuration
include $(CONFIG_DIR)/upstream.env

VERSION_FILE    := $(CONFIG_DIR)/version.txt
PACKAGE_VERSION := $(strip $(shell cat "$(VERSION_FILE)" 2>/dev/null))
PACKAGE_ID      ?= wiki.qaq.grok

BUILD_DIR   := $(ROOT_DIR)/build
PAYLOAD_DIR := $(BUILD_DIR)/payload
PKG_DIR     := $(BUILD_DIR)/Packages

UPSTREAM_FETCHER := $(ROOT_DIR)/scripts/fetch-upstream.sh
IOS_BUILDER      := $(ROOT_DIR)/scripts/build-ios.sh
DEB_PACKAGER     := $(ROOT_DIR)/scripts/package-deb.sh
VERSION_APPLIER  := $(ROOT_DIR)/scripts/apply-version.sh
DEVICE_INSTALLER := $(ROOT_DIR)/scripts/install-device.sh

PACKAGE_FLAVOR ?= roothide
ifeq ($(PACKAGE_FLAVOR),roothide)
PACKAGE_PREFIX       :=
PACKAGE_ARCHITECTURE := iphoneos-arm64e
else ifeq ($(PACKAGE_FLAVOR),rootless)
PACKAGE_PREFIX       := /var/jb
PACKAGE_ARCHITECTURE := iphoneos-arm64
else
$(error PACKAGE_FLAVOR must be roothide or rootless, got '$(PACKAGE_FLAVOR)')
endif

DEB_OUTPUT ?= $(PKG_DIR)/$(PACKAGE_ID)_$(PACKAGE_VERSION)_$(PACKAGE_ARCHITECTURE).deb

ifeq ($(PACKAGE_VERSION),)
$(error $(VERSION_FILE) is missing or empty; run make set-version VERSION=x.y.z)
endif

.PHONY: all help print-version print-upstream print-deb-path set-version \
	follow-upstream check fetch build package deb deb-roothide deb-rootless \
	debs checksums install clean

.NOTPARALLEL:

all: debs

help:
	@echo "grok $(PACKAGE_VERSION) — Grok Build for iOS on custom firmware"
	@echo "upstream: $(UPSTREAM_PACKAGE)@$(UPSTREAM_VERSION)"
	@echo "target:   $(ARCH)-apple-ios$(MIN_IOS)"
	@echo
	@echo "  check            Validate scripts, config, shim syntax, and packaging inputs"
	@echo "  fetch            Download and integrity-verify the pinned npm binary"
	@echo "  build            Retarget Mach-O to iOS, build s.dylib shim, verify all imports"
	@echo "  deb              Package one flavor (PACKAGE_FLAVOR=$(PACKAGE_FLAVOR))"
	@echo "  deb-roothide     Package for roothide (unprefixed, iphoneos-arm64e)"
	@echo "  deb-rootless     Package for rootless (/var/jb, iphoneos-arm64)"
	@echo "  debs             Both packages plus SHA256SUMS — what CI releases"
	@echo "  install          Install onto a device over SSH and smoke-test it"
	@echo "  follow-upstream  Validate and adopt the newest stable npm release, if newer"
	@echo "  clean            Remove build/"

print-version:
	@echo "$(PACKAGE_VERSION)"

print-upstream:
	@echo "$(UPSTREAM_PACKAGE)@$(UPSTREAM_VERSION)"

print-deb-path:
	@echo "$(DEB_OUTPUT)"

set-version:
	@test -n "$(VERSION)" || { echo "usage: make set-version VERSION=1.2.3" >&2; exit 64; }
	@"$(VERSION_APPLIER)" "$(VERSION)"

check:
	@echo "==> shell syntax"
	@for script in "$(ROOT_DIR)"/scripts/*.sh; do bash -n "$$script" || exit 1; done
	@if command -v shellcheck >/dev/null; then \
		shellcheck --severity=warning "$(ROOT_DIR)"/scripts/*.sh; \
	else \
		echo "    (shellcheck not installed; syntax check only)"; \
	fi
	@echo "==> patcher & verifier tests"
	@node --check "$(ROOT_DIR)/scripts/patch-binary.mjs"
	@node --test "$(ROOT_DIR)/scripts/test-patch-binary.mjs"
	@python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "$(ROOT_DIR)/scripts/verify-imports.py"
	@echo "==> config"
	@[[ "$(PACKAGE_VERSION)" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?$$ ]] || \
		{ echo "error: version '$(PACKAGE_VERSION)' must look like 1.2.3 or 1.2.3-2" >&2; exit 65; }
	@version="$(PACKAGE_VERSION)"; [[ "$${version%%-*}" == "$(UPSTREAM_VERSION)" ]] || \
		{ echo "error: version '$(PACKAGE_VERSION)' does not match UPSTREAM_VERSION '$(UPSTREAM_VERSION)'" >&2; exit 65; }
	@[[ "$(MIN_IOS)" =~ ^[0-9]+\.[0-9]+$$ ]] || \
		{ echo "error: MIN_IOS '$(MIN_IOS)' must look like 15.0" >&2; exit 65; }
	@[[ "$(UPSTREAM_INTEGRITY)" =~ ^sha512-[A-Za-z0-9+/]{86}==$$ ]] || \
		{ echo "error: UPSTREAM_INTEGRITY must be a SHA-512 SRI digest" >&2; exit 65; }
	@echo "==> packaging inputs"
	@for input in shim/compat.m packaging/DEBIAN/control packaging/grok.entitlements \
		packaging/grok.launcher.c packaging/release-notes.md \
		packaging/etc/grok/managed_config.toml scripts/check-skill-policy.sh; do \
		test -f "$(ROOT_DIR)/$$input" || { echo "error: missing $$input" >&2; exit 66; }; \
	done
	@plutil -lint "$(ROOT_DIR)/packaging/grok.entitlements"
	@python3 -m json.tool "$(ROOT_DIR)/docs/depiction.json" >/dev/null
	@"$(ROOT_DIR)/scripts/release-notes.sh" "v$(PACKAGE_VERSION)" >/dev/null
	@echo "==> skill policy"
	@"$(ROOT_DIR)/scripts/check-skill-policy.sh" --self-test \
		--config "$(ROOT_DIR)/packaging/etc/grok/managed_config.toml"
	@test -L "$(ROOT_DIR)/CLAUDE.md" && [[ "$$(readlink "$(ROOT_DIR)/CLAUDE.md")" == AGENTS.md ]] || \
		{ echo "error: CLAUDE.md must be a symlink to AGENTS.md" >&2; exit 65; }
	@echo "ok"

fetch:
	@"$(UPSTREAM_FETCHER)"

build: fetch
	@"$(IOS_BUILDER)"

package:
	@mkdir -p "$(PKG_DIR)"
	@PACKAGE_ID="$(PACKAGE_ID)" "$(DEB_PACKAGER)" \
		"$(PAYLOAD_DIR)" \
		"$(DEB_OUTPUT)" \
		"$(PACKAGE_VERSION)" \
		"$(PACKAGE_ARCHITECTURE)" \
		"$(PACKAGE_PREFIX)"

deb: build package

deb-roothide:
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=roothide deb

deb-rootless:
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=rootless deb

debs: build
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=roothide package
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=rootless package
	@$(MAKE) --no-print-directory checksums

checksums:
	@cd "$(PKG_DIR)" && shasum -a 256 \
		"$(PACKAGE_ID)_$(PACKAGE_VERSION)_iphoneos-arm64.deb" \
		"$(PACKAGE_ID)_$(PACKAGE_VERSION)_iphoneos-arm64e.deb" \
		| tee SHA256SUMS

install: debs
	@"$(DEVICE_INSTALLER)" "$(PKG_DIR)"

follow-upstream:
	@"$(ROOT_DIR)/scripts/follow-upstream.sh"

clean:
	rm -rf "$(BUILD_DIR)"
