#!/bin/bash
# =============================================================================
# Reproducible test of the Herd in-place version upgrade tool.
# =============================================================================
# Checks the LOGIC of herd-upgrade in a Fedora 45 container:
#   1. capivaraos-herd-upgrade builds and installs /usr/bin/herd-upgrade
#      (pulling in capivaraos-herd-repos);
#   2. --help exits 0; an invalid option and a target <= current exit != 0;
#   3. FAILS CLOSED: `check` refuses (exit 1) when the signed Herd repository
#      does not exist for the target release, the central safety behaviour;
#   4. RELEASES: with a local file:// repository holding capivaraos-herd-repos
#      for the target release, `check` passes the pre-flight (exit 0);
#   5. `download` with a failed pre-flight stops before touching dnf.
#   6. a root on LVM is reported as LVM when the check runs as a normal user;
#   7. no snapshot is ever taken, even on btrfs with a Snapper root config.
#
# Signature checks (gpgcheck/repo_gpgcheck) are covered by
# test-repo-signing.sh; the local repository here is unsigned on purpose, to
# isolate the tool's gate and version logic. Does not touch the host.
#
# Requires podman. Usage (from the repository root):
#   ./tests/test-upgrade.sh
# =============================================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v podman >/dev/null || { echo "ERROR: podman required" >&2; exit 1; }

podman run -i --rm \
    -v "${PROJECT_DIR}/rpm":/src/rpm:ro \
    -v "${PROJECT_DIR}/repo":/src/repo:ro \
    -v "${PROJECT_DIR}/keys":/src/keys:ro \
    -v "${PROJECT_DIR}/upgrade":/src/upgrade:ro \
    --security-opt label=disable \
    registry.fedoraproject.org/fedora:45 bash -s <<'EOS'
set -euo pipefail; export LC_ALL=C
ok(){ echo "  [OK] $*"; }; fail(){ echo "  [FAIL] $*"; exit 1; }
# runs a command that is EXPECTED to fail; ok if exit != 0
expect_fail(){ if "$@" >/tmp/ef.log 2>&1; then fail "expected failure, but it passed: $*"; fi; }

dnf install -y --setopt=install_weak_deps=False rpm-build createrepo_c >/dev/null 2>&1
mkdir -p ~/rpmbuild/{SOURCES,SPECS}
CUR="$(rpm -E %fedora)"; TGT=$((CUR + 1))

echo "== 1. build and install capivaraos-herd-upgrade =="
install -m0644 /src/repo/capivaraos-herd.repo ~/rpmbuild/SOURCES/
install -m0644 /src/repo/50-capivaraos-herd-keys.conf ~/rpmbuild/SOURCES/
install -m0644 /src/keys/RPM-GPG-KEY-capivaraos-herd ~/rpmbuild/SOURCES/
install -m0644 /src/keys/RPM-GPG-KEY-capivaraos-herd-reserve ~/rpmbuild/SOURCES/
install -m0755 /src/upgrade/bin/herd-upgrade ~/rpmbuild/SOURCES/
cp /src/rpm/capivaraos-herd-repos.spec /src/rpm/capivaraos-herd-upgrade.spec ~/rpmbuild/SPECS/
rpmbuild -bb ~/rpmbuild/SPECS/capivaraos-herd-repos.spec   >/dev/null 2>&1
rpmbuild -bb ~/rpmbuild/SPECS/capivaraos-herd-upgrade.spec >/dev/null 2>&1
REPOS=$(find ~/rpmbuild/RPMS -name 'capivaraos-herd-repos-*.rpm'|head -1)
UPG=$(find ~/rpmbuild/RPMS -name 'capivaraos-herd-upgrade-*.rpm'|head -1)
[ -f "$UPG" ] || fail "capivaraos-herd-upgrade not built"
dnf install -y "$REPOS" "$UPG" >/tmp/i.log 2>&1 || { tail -15 /tmp/i.log; fail "install failed"; }
[ -x /usr/bin/herd-upgrade ] && ok "/usr/bin/herd-upgrade installed and executable" || fail "binary missing"
rpm -q --requires capivaraos-herd-upgrade | grep -q '^dnf5' && ok "Requires dnf5" || fail "Requires dnf5 missing"

echo "== 2. argument guards =="
herd-upgrade --help >/tmp/h.log 2>&1 && grep -q 'in-place' /tmp/h.log && ok "--help exits 0" || fail "--help"
expect_fail herd-upgrade --invalid-option;             ok "invalid option refused"
expect_fail herd-upgrade --to "$CUR";                  ok "target == current refused"
expect_fail herd-upgrade --to abc;                     ok "non-numeric target refused"

echo "== 3. FAILS CLOSED: no Herd repository for f$TGT, check refuses =="
# A file:// baseurl that does not exist: the gate fails deterministically (no network or DNS).
cat >/etc/yum.repos.d/capivaraos-herd.repo <<'REPO'
[capivaraos-herd]
name=CapivaraOS Herd test (missing) $releasever
baseurl=file:///srv/repo-missing/herd/f$releasever/$basearch/stable/
enabled=1
gpgcheck=0
repo_gpgcheck=0
REPO
if herd-upgrade check --to "$TGT" >/tmp/c1.log 2>&1; then
  cat /tmp/c1.log; fail "check should have refused (repository missing)"
fi
# herd-upgrade reports in Portuguese: AUSENTE = missing.
grep -qi 'AUSENTE' /tmp/c1.log && ok "check fails the pre-flight (no Herd repository for f$TGT)" \
  || { cat /tmp/c1.log; fail "expected a missing-repository report"; }

echo "== 4. RELEASES: local file:// repository with capivaraos-herd-repos for f$TGT =="
ARCH="$(rpm -E %{_arch})"
REPO_ROOT="/srv/repo/herd/f${TGT}/${ARCH}/stable"
mkdir -p "$REPO_ROOT"; cp "$REPOS" "$REPO_ROOT/"
createrepo_c "$REPO_ROOT" >/dev/null 2>&1
# Test .repo (no gpg; signatures are covered by test-repo-signing.sh), with a
# baseurl whose $releasever/$basearch resolve to the local repository.
cat >/etc/yum.repos.d/capivaraos-herd.repo <<REPO
[capivaraos-herd]
name=CapivaraOS Herd test \$releasever
baseurl=file:///srv/repo/herd/f\$releasever/\$basearch/stable/
enabled=1
gpgcheck=0
repo_gpgcheck=0
REPO
if herd-upgrade check --to "$TGT" >/tmp/c2.log 2>&1; then
  grep -qi 'Pronto para upgrade' /tmp/c2.log && ok "check passes with the repository present for f$TGT" \
    || { cat /tmp/c2.log; fail "passed, but without the expected message"; }
else
  cat /tmp/c2.log; fail "check should pass (repository present)"
fi

echo "== 5. download stops when the pre-flight fails (dnf untouched) =="
# Point the repository at a missing path (enabled=0 would not do: --repo forces
# it on). The pre-flight then fails and download must stop BEFORE touching dnf.
cat >/etc/yum.repos.d/capivaraos-herd.repo <<'REPO'
[capivaraos-herd]
name=CapivaraOS Herd test (missing) $releasever
baseurl=file:///srv/repo-missing/herd/f$releasever/$basearch/stable/
enabled=1
gpgcheck=0
repo_gpgcheck=0
REPO
expect_fail herd-upgrade download --to "$TGT" --yes
grep -qi 'pré-voo reprovado\|Upgrade abortado' /tmp/ef.log && ok "download stopped at the pre-flight (nothing downloaded)" \
  || { cat /tmp/ef.log; fail "expected a stop at the pre-flight"; }

echo "== 6. LVM root detected without root privileges =="
# A container has no LVM, so findmnt and lsblk are replaced by stubs earlier in
# PATH. The lvs stub fails, as the real one does for a normal user: the answer
# must come from lsblk. The check runs as nobody.
mkdir -p /tmp/stub
cat >/tmp/stub/findmnt <<'STUB'
#!/bin/sh
case "$*" in *FSTYPE*) echo "${STUB_FSTYPE}" ;; *SOURCE*) echo "${STUB_SOURCE}" ;; esac
STUB
# lsblk answers "lvm" only for /dev/mapper/* and records the device it
# was asked about, so the test also sees that "[/subvolume]" was removed.
cat >/tmp/stub/lsblk <<'STUB'
#!/bin/sh
for a; do last="$a"; done
echo "$last" >/tmp/lsblk-arg
case "$last" in /dev/mapper/*) echo lvm ;; *) echo part ;; esac
STUB
printf '#!/bin/sh\nexit 5\n' >/tmp/stub/lvs
chmod 0755 /tmp/stub/*
chmod 1777 /tmp
# The repository still points at the missing path from section 5, so every
# check below fails the pre-flight: exit 1 comes from the repository gate,
# whatever the snapshot line says.
as_nobody(){ rm -f /tmp/lsblk-arg; rc=0; setpriv --reuid=65534 --regid=65534 --clear-groups \
  env PATH="/tmp/stub:$PATH" HOME=/tmp "$@" >/tmp/l.log 2>&1 || rc=$?; }
as_nobody env STUB_FSTYPE=xfs STUB_SOURCE=/dev/mapper/vg-root herd-upgrade check --to "$TGT"
grep -q 'raiz em LVM' /tmp/l.log && ok "LVM root reported as LVM for a normal user" \
  || { cat /tmp/l.log; fail "LVM root not detected without root"; }
[ "$rc" -eq 1 ] && ok "exit status still set by the repository gate (1)" \
  || { cat /tmp/l.log; fail "check exited $rc, expected 1"; }
as_nobody env STUB_FSTYPE=btrfs STUB_SOURCE='/dev/mapper/vg-root[/root]' herd-upgrade check --to "$TGT"
grep -q 'raiz em LVM' /tmp/l.log && ok "btrfs subvolume on LVM reported as LVM" \
  || { cat /tmp/l.log; fail "btrfs subvolume on LVM not detected"; }
grep 'lvcreate' /tmp/l.log | grep -q '\[' && { cat /tmp/l.log; fail "lvcreate example keeps the [/subvolume] suffix"; }
grep -q 'lvcreate -s -n root_pre_f[0-9]* -l 100%FREE /dev/mapper/vg-root$' /tmp/l.log && ok "lvcreate example: 100%FREE, device only" \
  || { cat /tmp/l.log; fail "lvcreate example does not match"; }
grep -q 'lvremove -y vg/root_pre_f[0-9]*$' /tmp/l.log && ok "lvremove example names vg/root_pre_fN" \
  || { cat /tmp/l.log; fail "lvremove example does not match"; }
as_nobody env STUB_FSTYPE=xfs STUB_SOURCE=/dev/mapper/my--vg-root herd-upgrade check --to "$TGT"
grep -q 'lvremove -y my-vg/root_pre_f[0-9]*$' /tmp/l.log && ok "volume group name with a dash read correctly" \
  || { cat /tmp/l.log; fail "volume group with a dash misread"; }
as_nobody env STUB_FSTYPE=ext4 STUB_SOURCE=/dev/vda4 herd-upgrade check --to "$TGT"
grep -q '\[snapshot\] nenhum snapshot' /tmp/l.log && ok "partition root reported as not LVM" \
  || { cat /tmp/l.log; fail "plain partition misreported"; }
as_nobody env STUB_FSTYPE=btrfs STUB_SOURCE='/dev/vda3[/root]' herd-upgrade check --to "$TGT"
grep -q '\[snapshot\] nenhum snapshot' /tmp/l.log && ok "btrfs subvolume source reported as not LVM" \
  || { cat /tmp/l.log; fail "btrfs subvolume source misreported"; }
[ "$(cat /tmp/lsblk-arg 2>/dev/null)" = /dev/vda3 ] && ok "lsblk asked about /dev/vda3, without [/root]" \
  || fail "lsblk was asked about '$(cat /tmp/lsblk-arg 2>/dev/null)'"

echo "== 7. no snapshot is taken, even on btrfs with a Snapper root config =="
# snapper and dnf5 stubs record any call. The download runs as root, past the
# failed repository check (--allow-missing-herd-repo), up to the dnf5 call.
cat >/tmp/stub/snapper <<'STUB'
#!/bin/sh
[ "$1" = list-configs ] && { echo "root | /"; exit 0; }
echo "$*" >>/tmp/snapper-calls
STUB
cat >/tmp/stub/dnf5 <<'STUB'
#!/bin/sh
echo "$*" >>/tmp/dnf5-calls
STUB
chmod 0755 /tmp/stub/snapper /tmp/stub/dnf5
rm -f /tmp/snapper-calls /tmp/dnf5-calls
env PATH="/tmp/stub:$PATH" STUB_FSTYPE=btrfs STUB_SOURCE='/dev/vda3[/root]' \
  herd-upgrade download --to "$TGT" --allow-missing-herd-repo >/tmp/s.log 2>&1 || true
grep -q 'system-upgrade download' /tmp/dnf5-calls 2>/dev/null && ok "download reached the dnf5 step" \
  || { cat /tmp/s.log; fail "download did not reach dnf5"; }
[ ! -e /tmp/snapper-calls ] && ok "snapper never called (no snapshot created)" \
  || { cat /tmp/snapper-calls; fail "snapper was called"; }
grep -q 'Nenhum snapshot é feito' /tmp/s.log && ok "download says no snapshot is taken" \
  || { cat /tmp/s.log; fail "no-snapshot notice missing"; }
[ "$(grep -c 'lvcreate' /tmp/s.log)" -le 1 ] && ok "snapshot advice printed once" \
  || { cat /tmp/s.log; fail "snapshot advice repeated"; }
rm -f /tmp/dnf5-calls; rc=0
env PATH="/tmp/stub:$PATH" STUB_FSTYPE=xfs STUB_SOURCE=/dev/mapper/vg-root \
  herd-upgrade download --to "$TGT" --allow-missing-herd-repo --no-snapshot >/tmp/s.log 2>&1 || rc=$?
[ "$rc" -eq 0 ] && grep -q 'system-upgrade download' /tmp/dnf5-calls && ! grep -q 'Nenhum snapshot é feito' /tmp/s.log \
  && ok "--no-snapshot accepted; skips the note before the download" \
  || { cat /tmp/s.log; fail "--no-snapshot"; }

echo; echo "== RESULT: upgrade OK (build+install, guards, fail-closed, release, safe stop, LVM check, no snapshot) =="
EOS
