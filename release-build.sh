#!/bin/bash
# =============================================================================
# Final release build of Herd by CapivaraOS (Community) for the host
# architecture (x86_64 or aarch64).
# =============================================================================
# Produces the two release images and their checksums:
#   - out/CapivaraOS-HERD-${VERSION}-${ARCH}.qcow2           (cloud/VM, cloud-init)
#   - out/CapivaraOS-HERD-${VERSION}-${ARCH}.installer.iso   (branded installer, lorax)
#   - out/SHA256SUMS.${ARCH}
#   - out/SOURCE.${ARCH}   (version, architecture and git commit of the build)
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

# A release build checks every signature and comes from a clean git checkout;
# the commit is written next to the checksums, so the x86_64 and aarch64
# builds can be compared before the joined SHA256SUMS is signed.
[ -z "${HERD_TEST_UNSIGNED:-}" ] || { echo "ERROR: HERD_TEST_UNSIGNED is set; a release build checks every signature." >&2; exit 1; }
# git runs as root here: trust this checkout only for these two commands and
# turn off fsmonitor, so a setting in .git/config runs nothing as root.
rgit() { GIT_OPTIONAL_LOCKS=0 git -c safe.directory="$REPO_DIR" -c core.fsmonitor=false -C "$REPO_DIR" "$@"; }
COMMIT="$(rgit rev-parse HEAD 2>/dev/null)" \
    || { echo "ERROR: not a git checkout; build a release from a clone of the tag." >&2; exit 1; }
[ -z "$(rgit status --porcelain --untracked-files=all)" ] \
    || { echo "ERROR: the checkout has uncommitted or untracked files." >&2; exit 1; }

QCOW2="CapivaraOS-HERD-${VERSION}-${ARCH}.qcow2"
ISO="CapivaraOS-HERD-${VERSION}-${ARCH}.installer.iso"
SUMS="SHA256SUMS.${ARCH}"
SOURCE="SOURCE.${ARCH}"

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
{
    printf 'version %s\narch %s\ncommit %s\n' "$VERSION" "$ARCH" "$COMMIT"
    # The Herd packages the ISO was built from (the checked copy) and the
    # keys they were checked with: the two architectures must match.
    ( cd /var/tmp/herd-iso/herd-local && sha256sum capivaraos-herd-*.rpm ) | sed 's/^/herd-rpm /'
    for k in keys/RPM-GPG-KEY-capivaraos-herd keys/RPM-GPG-KEY-capivaraos-herd-reserve; do
        printf 'key %s %s\n' "$(sha256sum "$REPO_DIR/$k" | cut -d' ' -f1)" "$k"
    done
} > "$SOURCE"
chown "$OWNER":"$OWNER" "$SUMS" "$SOURCE"

echo
echo "==> Release images:"
ls -lh "$QCOW2" "$ISO"
echo
echo "==> ${SUMS}:"
cat "$SUMS"
echo "==> ${SOURCE}:"
cat "$SOURCE"
