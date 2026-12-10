#!/bin/bash
# =============================================================================
# Final release build of Herd by CapivaraOS (Community) for the host
# architecture (x86_64 or aarch64).
# =============================================================================
# Produces the two release images and their checksums:
#   - out/CapivaraOS-HERD-${VERSION}-${ARCH}.qcow2           (cloud/VM, cloud-init)
#   - out/CapivaraOS-HERD-${VERSION}-${ARCH}.installer.iso   (branded installer, lorax)
#   - out/SHA256SUMS.${ARCH}
#
# osbuild and lorax build for the host architecture: run this once on an
# x86_64 host and once on an aarch64 host. The published SHA256SUMS is the
# two SHA256SUMS.<arch> files joined, and is signed after that.
#
# Before running: the six Herd RPMs (branding, hardening, logos, repos,
# autoupdate, upgrade) at their release versions are built and served from
# the local repository /var/tmp/capivaraos-herd-repo (see build-iso.sh). The
# RPMs are noarch, so the same files serve both architectures. This script
# only does the part that needs root.
#
# Usage (in a terminal with sudo):
#   cd <repository root> && sudo ./release-build.sh
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OWNER="${SUDO_USER:-${OWNER:-$(id -un)}}"
ARCH="$(uname -m)"
cd "$REPO_DIR"

case "$ARCH" in
    x86_64|aarch64) ;;
    *) echo "ERROR: unsupported architecture ${ARCH} (x86_64 or aarch64)." >&2; exit 1 ;;
esac

# The version comes from the blueprint (single source); do not set it here.
VERSION="$(awk -F'"' '/^version[[:space:]]*=/{print $2; exit}' blueprints/capivaraos-herd.toml)"
[ -n "$VERSION" ] || { echo "ERROR: could not read the version from the blueprint" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || { echo "ERROR: run with sudo -> sudo ./release-build.sh" >&2; exit 1; }

QCOW2="CapivaraOS-HERD-${VERSION}-${ARCH}.qcow2"
ISO="CapivaraOS-HERD-${VERSION}-${ARCH}.installer.iso"
SUMS="SHA256SUMS.${ARCH}"

echo "########## 1/3: qcow2 (osbuild, ${ARCH}) ##########"
./build.sh qcow2

echo "########## 2/3: branded installer ISO (lorax + repository, forced rebuild, ${ARCH}) ##########"
# Rebuild lorax and the offline repository: the RPMs changed.
FORCE_LORAX=1 FORCE_REPO=1 ./build-iso.sh

echo "########## cleanup: remove the osbuild ISO (not a release image) ##########"
rm -f "$REPO_DIR/out/CapivaraOS-HERD-${VERSION}-${ARCH}.iso"

echo "########## 3/3: owner and checksums ##########"
chown -R "$OWNER":"$OWNER" "$REPO_DIR/out"
cd "$REPO_DIR/out"
sha256sum "$QCOW2" "$ISO" > "$SUMS"
chown "$OWNER":"$OWNER" "$SUMS"

echo
echo "==> Release images:"
ls -lh "$QCOW2" "$ISO"
echo
echo "==> ${SUMS}:"
cat "$SUMS"
