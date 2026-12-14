#!/bin/bash
# =============================================================================
# Builds the BRANDED, OFFLINE CapivaraOS Herd installer ISO.
# =============================================================================
# Unlike build.sh (osbuild: qcow2 + image-installer, whose installer carries
# fixed Fedora branding), this ISO is built with lorax + mkksiso so that the
# INSTALLER (boot menu and Anaconda screens) carries the CapivaraOS brand:
#
#   1. lorax   → branded installer (product name "Herd by CapivaraOS" and the
#      artwork of capivaraos-herd-logos in place of fedora-logos).
#   2. dnf     → downloads @core + the Herd package set (+ deps) into a local
#      repository (makes the installation OFFLINE).
#   3. mkksiso → injects the server kickstart and the repository into the lorax
#      boot.iso, pointing Anaconda at it (inst.repo=hd:LABEL=...:/repo).
#
# PREREQUISITES (needs root for lorax/dnf):
#   sudo dnf install -y lorax createrepo_c
#   The six Herd RPMs (branding, hardening, logos, repos, autoupdate, upgrade)
#   built and served from the repository:
#       for s in "" -hardening -logos -repos -autoupdate -upgrade; do
#           ./rpm/build-rpm${s}.sh
#       done
#       mkdir -p /var/tmp/capivaraos-herd-repo
#       cp ~/rpmbuild/RPMS/noarch/capivaraos-herd-{branding,hardening,logos}-*.rpm \
#          ~/rpmbuild/RPMS/noarch/capivaraos-herd-{repos,autoupdate,upgrade}-*.rpm \
#          /var/tmp/capivaraos-herd-repo/
#       createrepo_c /var/tmp/capivaraos-herd-repo
#   The packages must be signed with a Herd key (keys/): this script copies
#   them into $WORK, checks every signature there and builds from that copy.
#   For a test build from unsigned packages: sudo HERD_TEST_UNSIGNED=1
#   ./build-iso.sh (Herd signatures not checked; release-build.sh refuses it).
#
# Usage:  sudo ./build-iso.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tools/build-guards.sh
. "$SCRIPT_DIR/tools/build-guards.sh"
BLUEPRINT_TOML="$SCRIPT_DIR/blueprints/capivaraos-herd.toml"
VERSION="$(awk -F'"' '/^version[[:space:]]*=/{print $2; exit}' "$BLUEPRINT_TOML")"
ARCH="$(uname -m)"
RELEASEVER=45                       # Herd 2.x = Fedora 45 (see build.sh)
PRODUCT="Herd by CapivaraOS"
VARIANT="Server"
VOLID="CapivaraOS-HERD-${VERSION}"  # <= 32 chars (ISO9660); matches inst.repo
# Kickstart embedded in the ISO. Override with KS=/path/other.ks ./build-iso.sh
# (for example a variant with autopart --encrypted already set).
KS="${KS:-$SCRIPT_DIR/kickstart/capivaraos-herd.ks}"
BRANDING_REPO="/var/tmp/capivaraos-herd-repo"
OUT="$SCRIPT_DIR/out"
WORK="/var/tmp/herd-iso"
ISO_OUT="$OUT/CapivaraOS-HERD-${VERSION}-${ARCH}.installer.iso"

# Payload package set (MIRRORS the kickstart %packages). Keep them in sync:
# this is what goes into the offline repository; the kickstart is what Anaconda
# installs from it.
PAYLOAD_PKGS=(
    kernel capivaraos-herd-branding capivaraos-herd-hardening
    capivaraos-herd-repos capivaraos-herd-autoupdate capivaraos-herd-upgrade
    cloud-init qemu-guest-agent openssh-server fastfetch
    firewalld chrony cockpit cockpit-storaged cockpit-networkmanager
    cockpit-packagekit glibc-langpack-pt glibc-langpack-en
    systemd-pam kmscon cryptsetup
)

# Bootloader packages for an offline install. Some are not @core dependencies,
# and they differ per architecture: x86_64 boots by BIOS or UEFI, aarch64 by
# UEFI only. osbuild and lorax build for the host architecture, so an aarch64
# ISO is built on an aarch64 host.
# Anaconda installs its boot loader packages from the offline repository, so
# every package it asks for must be there (pyanaconda bootloader/efi.py and
# grub2.py): the UEFI list is grub2-efi-<arch>, shim-<arch> and
# efibootmgr, grub2-tools, grub2-tools-extra, grubby; aarch64 also needs
# grub2-efi-aa64-cdboot. A missing one stops a UEFI install.
EFI_COMMON=(efibootmgr grub2-tools grub2-tools-extra grubby)
# Unless given --nomacboot, lorax stops when hfsplus-tools is missing, though no
# template uses it; the lorax package requires it only on x86_64.
LORAX_ARCH_OPTS=()
[ "$ARCH" = aarch64 ] && LORAX_ARCH_OPTS=(--nomacboot)
case "$ARCH" in
    x86_64)  BOOT_PKGS=(grub2-pc grub2-pc-modules grub2-efi-x64 grub2-efi-x64-modules shim-x64 "${EFI_COMMON[@]}") ;;
    aarch64) BOOT_PKGS=(grub2-efi-aa64 grub2-efi-aa64-modules grub2-efi-aa64-cdboot shim-aa64 "${EFI_COMMON[@]}") ;;
    *) echo "ERROR: unsupported architecture ${ARCH} (x86_64 or aarch64)." >&2; exit 1 ;;
esac

echo "==> Herd by CapivaraOS installer ISO ${VERSION} (${ARCH})"

# ── Sanity checks ────────────────────────────────────────────────────────────
[ "$(id -u)" -eq 0 ] || { echo "ERROR: run with sudo (lorax and dnf need root)." >&2; exit 1; }
OSVER="$(. /etc/os-release && echo "${VERSION_ID:-?}")"
[ "$OSVER" = "$RELEASEVER" ] || echo "WARNING: host is Fedora ${OSVER}, not ${RELEASEVER}." >&2
for t in lorax mkksiso createrepo_c dnf; do
    command -v "$t" >/dev/null || { echo "ERROR: '$t' not found (dnf install lorax createrepo_c)." >&2; exit 1; }
done
for rpm in capivaraos-herd-branding capivaraos-herd-hardening capivaraos-herd-logos \
           capivaraos-herd-repos capivaraos-herd-autoupdate capivaraos-herd-upgrade; do
    ls "$BRANDING_REPO/${rpm}"-*.rpm >/dev/null 2>&1 || {
        echo "ERROR: ${rpm} is not in ${BRANDING_REPO}. Run the build-rpm scripts and createrepo_c (see the header)." >&2
        exit 1
    }
done

# Inputs and work area are checked before anything runs as root from them:
# $WORK must be root's (any account can create it first under /var/tmp), and
# every Herd package must be signed by a Herd key (HERD_TEST_UNSIGNED=1 skips
# that check, for test builds only).
guard_root_dir "$WORK"
# The Herd packages are used only from this checked copy inside $WORK.
HERD_LOCAL="$WORK/herd-local"
guard_stage_herd "$BRANDING_REPO" "$HERD_LOCAL" "$SCRIPT_DIR"
FEDORA_KEY="$(guard_fedora_key "$RELEASEVER")"
mapfile -t HERD_KEYS < <(guard_herd_keys "$SCRIPT_DIR")
if [ "${HERD_TEST_UNSIGNED:-}" = 1 ]; then
    HERD_GPG="gpgcheck=0"
else
    HERD_GPG="gpgcheck=1
gpgkey=file://${HERD_KEYS[0]} file://${HERD_KEYS[1]}"
fi
mkdir -p "$OUT"
BOOT_ISO="$WORK/lorax/images/boot.iso"

# Repository files. Fedora packages are checked against the Fedora release
# key. The lorax set excludes fedora-logos (see step 1); the payload set
# (step 2) does not, and is the ONLY repository set the payload download
# reads, so no repository configured on the build host can feed the ISO.
REPODIR="$WORK/repos.d"
PAYLOAD_REPODIR="$WORK/payload-repos.d"
rm -rf "$REPODIR" "$PAYLOAD_REPODIR"
mkdir -m 0755 "$REPODIR" "$PAYLOAD_REPODIR"
# metalink, not a fixed baseurl: it brings the mirror list with checksums and
# fails over automatically. A single baseurl hits one mirror and, if that
# mirror is incomplete, returns 404 with no alternative.
fedora_repos() {  # $1: extra line (exclude=...) or empty
    cat <<EOF
[fedora]
name=Fedora ${RELEASEVER} - ${ARCH}
metalink=https://mirrors.fedoraproject.org/metalink?repo=fedora-${RELEASEVER}&arch=${ARCH}
enabled=1
gpgcheck=1
gpgkey=file://${FEDORA_KEY}
$1

[updates]
name=Fedora ${RELEASEVER} - ${ARCH} - Updates
metalink=https://mirrors.fedoraproject.org/metalink?repo=updates-released-f${RELEASEVER}&arch=${ARCH}
enabled=1
gpgcheck=1
gpgkey=file://${FEDORA_KEY}
$1
EOF
}
fedora_repos "exclude=fedora-logos" > "$REPODIR/fedora.repo"
cat > "$REPODIR/herd-local.repo" <<EOF
[herd-local]
name=CapivaraOS HERD local
baseurl=file://${HERD_LOCAL}
enabled=1
${HERD_GPG}
EOF
fedora_repos "" > "$PAYLOAD_REPODIR/fedora.repo"

# ── 1. Branded installer (lorax) ─────────────────────────────────────────────
# -i capivaraos-herd-logos: lorax installs "fedora-logos" by name (derived from
#    the release). Our package Provides fedora-logos and the real fedora-logos
#    is excluded from the Fedora repositories below, so dnf installs ours and
#    Anaconda gets our artwork. Do NOT use -e fedora-logos (lorax removepkg
#    fails on a package that is not installed).
#    -p/-v/-t: product name in the boot menu and in .buildstamp.
# lorax requires that the output directory does NOT exist.
# Reuses an installer already built (lorax is the longest step). To force a
# rebuild, delete $WORK/lorax or run with FORCE_LORAX=1.
# An installer built in test mode is never reused by a signed build, nor the
# other way round: the mode is written next to it.
LORAX_MODE=signed
[ "${HERD_TEST_UNSIGNED:-}" = 1 ] && LORAX_MODE=test-unsigned
if [ -f "$BOOT_ISO" ] && [ -z "${FORCE_LORAX:-}" ] \
        && [ "$(cat "$WORK/lorax.mode" 2>/dev/null)" = "$LORAX_MODE" ]; then
    echo "==> 1/3: reusing the existing lorax output ($BOOT_ISO). (FORCE_LORAX=1 rebuilds it)"
else
rm -f "$WORK/lorax.mode"
rm -rf "$WORK/lorax"
echo "==> 1/3: lorax (branded installer)..."
# The real fedora-logos is EXCLUDED from the Fedora repositories in
# $REPODIR, so our capivaraos-herd-logos (Provides fedora-logos) is the ONLY
# provider when lorax runs "installpkg fedora-logos".
lorax -p "$PRODUCT" -v "$VERSION" -r "$VERSION" -t "$VARIANT" \
    --volid "$VOLID" \
    --isfinal \
    "${LORAX_ARCH_OPTS[@]}" \
    -i capivaraos-herd-logos \
    --repo "$REPODIR/fedora.repo" \
    --repo "$REPODIR/herd-local.repo" \
    "$WORK/lorax"
echo "$LORAX_MODE" > "$WORK/lorax.mode"
fi

[ -f "$BOOT_ISO" ] || { echo "ERROR: lorax did not produce ${BOOT_ISO}." >&2; exit 1; }

# ── 2. Offline repository (payload) ──────────────────────────────────────────
# Reuses the repository if it exists (FORCE_REPO=1 rebuilds it), so a change to
# the kickstart only reruns mkksiso (seconds). Reused only when COMPLETE
# (repomd.xml AND at least one RPM): $WORK is persistent under /var/tmp, and an
# EMPTY repository left by an earlier run would give an ISO with an empty /repo
# (Anaconda: "Nothing useful found", installation stuck).
if [ -f "$WORK/repo/repodata/repomd.xml" ] && ls "$WORK/repo"/*.rpm >/dev/null 2>&1 \
   && [ -z "${FORCE_REPO:-}" ]; then
    echo "==> 2/3: reusing the existing offline repository ($(ls "$WORK/repo"/*.rpm | wc -l) RPMs). (FORCE_REPO=1 rebuilds it)"
else
rm -rf "$WORK/repo" "$WORK/dnfcache" "$WORK/instroot"
# dnf5 'install --downloadonly' accepts GROUPS (@core) and resolves the whole
# transaction; packages go to a dedicated cachedir (keepcache) and are collected
# from there. kernel and bootloader are listed explicitly: they are not @core
# dependencies, but Anaconda needs them for a bootable offline installation.
echo "==> 2/3: downloading payload packages into the offline repository..."
mkdir -p "$WORK/repo"
DNFCACHE="$WORK/dnfcache"
# --use-host-config: without it, with an empty --installroot dnf5 loads no
# repository at all ("No repositories were loaded from the installroot").
# reposdir then replaces the host's repository directories with the payload
# set, so only Fedora and herd-local are read. --downloadonly runs no
# transaction and checks no signature; the check after createrepo_c does.
HERD_LOCAL_OPTS=(--setopt=herd-local.gpgcheck=0)
[ "${HERD_TEST_UNSIGNED:-}" = 1 ] || HERD_LOCAL_OPTS=(--setopt=herd-local.gpgcheck=1
    "--setopt=herd-local.gpgkey=file://${HERD_KEYS[0]},file://${HERD_KEYS[1]}")
dnf -y --releasever="$RELEASEVER" \
    --installroot="$WORK/instroot" --use-host-config \
    --setopt=reposdir="$PAYLOAD_REPODIR" \
    --repofrompath="herd-local,file://${HERD_LOCAL}" \
    "${HERD_LOCAL_OPTS[@]}" \
    --setopt=install_weak_deps=False \
    --setopt=cachedir="$DNFCACHE" --setopt=keepcache=1 \
    install --downloadonly \
    @core NetworkManager kernel dracut \
    "${BOOT_PKGS[@]}" \
    grub2-tools-minimal \
    lvm2 mdadm dosfstools xfsprogs e2fsprogs btrfs-progs \
    "${PAYLOAD_PKGS[@]}"
# Collect the downloaded RPMs from the cache.
find "$DNFCACHE" -name '*.rpm' -exec cp -n {} "$WORK/repo/" \;
# file:// packages (our RPMs) may not reach the cache; copy them directly.
# Includes the project packages the INSTALLED system uses (branding, hardening,
# repos, autoupdate, upgrade). Does NOT include capivaraos-herd-logos: it is
# for the installer only (lorax), Provides fedora-logos, and must not enter the
# installed system's repository. fastfetch comes from Fedora, via the cache.
cp -n "$HERD_LOCAL"/capivaraos-herd-branding-*.rpm \
      "$HERD_LOCAL"/capivaraos-herd-hardening-*.rpm \
      "$HERD_LOCAL"/capivaraos-herd-repos-*.rpm \
      "$HERD_LOCAL"/capivaraos-herd-autoupdate-*.rpm \
      "$HERD_LOCAL"/capivaraos-herd-upgrade-*.rpm "$WORK/repo/" 2>/dev/null || true
# comps (groups) so that the kickstart @core resolves in Anaconda.
# Looked for in this run's own cache only. Without comps,
# @core does not resolve in Anaconda, so a missing comps file stops the build.
COMPS_ZST="$(find "$DNFCACHE" -path '*fedora*' -name '*comps-Everything*.xml.zst' 2>/dev/null | head -1)"
[ -n "$COMPS_ZST" ] || guard_die "Fedora comps not found in ${DNFCACHE}; @core would not resolve in Anaconda."
zstd -dc "$COMPS_ZST" > "$WORK/comps.xml"
createrepo_c -g "$WORK/comps.xml" "$WORK/repo" >/dev/null
echo "    $(ls "$WORK/repo"/*.rpm 2>/dev/null | wc -l) RPMs in the offline repository."
fi

# Sanity lock: the offline repository must NOT reach the ISO empty (installation
# would fail with "Nothing useful found for the HDD source" in Anaconda).
# Requires repomd and at least 50 RPMs.
RPM_COUNT=$(ls "$WORK/repo"/*.rpm 2>/dev/null | wc -l)
[ -f "$WORK/repo/repodata/repomd.xml" ] && [ "$RPM_COUNT" -ge 50 ] || {
    echo "ERROR: offline repository invalid or empty (${RPM_COUNT} RPMs, repomd $([ -f "$WORK/repo/repodata/repomd.xml" ] && echo ok || echo MISSING))." >&2
    echo "       Run with FORCE_REPO=1 and check the download in step 2/3." >&2
    exit 1
}

# Every package that goes into the ISO is signature-checked, also when the
# repository was reused from an earlier run: Fedora packages against the
# Fedora key, Herd packages against the Herd keys (not checked with
# HERD_TEST_UNSIGNED=1; that ISO is for tests only).
mapfile -t PAYLOAD_RPMS < <(find "$WORK/repo" -maxdepth 1 -type f -name '*.rpm' | sort)
if [ "${HERD_TEST_UNSIGNED:-}" = 1 ]; then
    mapfile -t PAYLOAD_RPMS < <(printf '%s\n' "${PAYLOAD_RPMS[@]}" | grep -v '/capivaraos-herd-[^/]*$')
    guard_check_rpms "$FEDORA_KEY" -- "${PAYLOAD_RPMS[@]}"
else
    guard_check_rpms "$FEDORA_KEY" "${HERD_KEYS[@]}" -- "${PAYLOAD_RPMS[@]}"
fi
echo "    ${#PAYLOAD_RPMS[@]} payload packages: signatures OK."

# Every boot loader package Anaconda asks for is in the offline repository.
for p in "${BOOT_PKGS[@]}"; do
    compgen -G "$WORK/repo/${p}-[0-9]*.rpm" >/dev/null \
        || guard_die "boot loader package ${p} is missing from the offline repository; the installer would stop. Rebuild it with FORCE_REPO=1."
done
echo "    boot loader packages present: ${BOOT_PKGS[*]}"

# ── 3. Inject kickstart + repository into the ISO (mkksiso) ─────────────────
# -a adds the repository at /repo on the ISO; -c points Anaconda at it; --ks
# embeds the kickstart (adds inst.ks= to the boot command line).
echo "==> 3/3: mkksiso (kickstart and offline repository)..."
rm -f "$ISO_OUT"
mkksiso --ks "$KS" \
    -a "$WORK/repo" \
    -c "inst.repo=hd:LABEL=${VOLID}:/repo" \
    -V "$VOLID" \
    "$BOOT_ISO" "$ISO_OUT"

echo
echo "==> Done: $ISO_OUT"
ls -lh "$ISO_OUT"
