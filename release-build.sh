#!/bin/bash
# =============================================================================
# Final release build of Herd by CapivaraOS (Community, x86_64).
# =============================================================================
# Produces the two release images and their checksums:
#   - out/CapivaraOS-HERD-${VERSION}-x86_64.qcow2           (cloud/VM, cloud-init)
#   - out/CapivaraOS-HERD-${VERSION}-x86_64.installer.iso   (branded installer, lorax)
#   - out/SHA256SUMS
#
# Before running: the 3 RPMs (branding, hardening, logos, at their current
# versions) are built and the local repository /var/tmp/capivaraos-herd-repo
# is filled and indexed with createrepo. This script only does the part that
# needs root.
#
# Usage (in a terminal with sudo):
#   cd <repository root> && sudo ./release-build.sh
# =============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OWNER="${SUDO_USER:-${OWNER:-$(id -un)}}"
cd "$REPO_DIR"

# The version comes from the blueprint (single source); do not set it here.
VERSION="$(awk -F'"' '/^version[[:space:]]*=/{print $2; exit}' blueprints/capivaraos-herd.toml)"
[ -n "$VERSION" ] || { echo "ERRO: não consegui ler a versão do blueprint" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || { echo "ERRO: rode com sudo -> sudo ./release-build.sh" >&2; exit 1; }

echo "########## 1/3: qcow2 (osbuild) ##########"
./build.sh qcow2

echo "########## 2/3: ISO instaladora brandeada (lorax + repo, REBUILD forcado) ##########"
# Rebuild lorax and the offline repository: the RPMs changed.
FORCE_LORAX=1 FORCE_REPO=1 ./build-iso.sh

echo "########## limpeza: remove ISO osbuild antiga (nao e artefato de release) ##########"
rm -f "$REPO_DIR/out/CapivaraOS-HERD-${VERSION}-x86_64.iso"

echo "########## 3/3: dono + checksums ##########"
chown -R "$OWNER":"$OWNER" "$REPO_DIR/out"
cd "$REPO_DIR/out"
sha256sum CapivaraOS-HERD-${VERSION}-x86_64.qcow2 \
          CapivaraOS-HERD-${VERSION}-x86_64.installer.iso > SHA256SUMS
chown "$OWNER":"$OWNER" SHA256SUMS

echo
echo "==> Artefatos de release:"
ls -lh CapivaraOS-HERD-${VERSION}-x86_64.qcow2 CapivaraOS-HERD-${VERSION}-x86_64.installer.iso
echo
echo "==> SHA256SUMS:"
cat SHA256SUMS
