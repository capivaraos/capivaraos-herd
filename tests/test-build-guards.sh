#!/bin/bash
# =============================================================================
# Reproducible test of tools/build-guards.sh (checks done by the image builds).
# =============================================================================
# In a Fedora 45 container, with a throwaway key standing in for the Herd keys:
#   1. directories: a symlink, a directory owned by another account and a
#      group-writable directory are refused; a root-owned 0755 one is accepted;
#      guard_root_dir refuses a directory another account created first;
#   2. Herd packages: signed ones pass; unsigned, tampered, wrong-key and
#      other-writable ones are refused, also one whose file name contains
#      "digests signatures OK"; every refusal prints its reason, also under
#      set -e; HERD_TEST_UNSIGNED=1 skips signatures but not owner and mode;
#   2b. the checked copy: root's, indexed, hashes listed, removed after a
#      refusal; a symlink to a root-only file and a FIFO are refused and not
#      read; a non-Herd package or one in a
#      subdirectory of the input is refused;
#   3. Fedora packages pass with the Fedora key and are refused without it.
# Does not touch the host. Requires podman. Usage (from the repository root):
#   ./tests/test-build-guards.sh
# =============================================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v podman >/dev/null || { echo "ERROR: podman required" >&2; exit 1; }

podman run -i --rm \
    -v "${PROJECT_DIR}/tools":/src/tools:ro \
    --security-opt label=disable \
    registry.fedoraproject.org/fedora:45 bash -s <<'EOS'
set -uo pipefail; export LC_ALL=C
ok(){ echo "  [OK] $*"; }; fail(){ echo "  [FAIL] $*"; exit 1; }
# Each guard exits on refusal, so it runs in a subshell.
refused(){ if ( "$@" ) >/tmp/g.log 2>&1; then fail "accepted: $*"; fi
    grep -q -E 'REFUSED|ERROR' /tmp/g.log || { cat /tmp/g.log; fail "refused without a message: $*"; }; }
accepted(){ ( "$@" ) >/tmp/g.log 2>&1 || { cat /tmp/g.log; fail "refused: $*"; }; }
. /src/tools/build-guards.sh

dnf -q install -y rpm-sign gnupg2 createrepo_c util-linux python3 >/dev/null 2>&1
useradd -m other
FK="$(guard_fedora_key 45)"

echo "== 1. directories =="
mkdir -m 0755 /var/tmp/good;  accepted guard_dir /var/tmp/good 0; ok "root-owned 0755 accepted"
ln -s /var/tmp/good /var/tmp/link; refused guard_dir /var/tmp/link 0; ok "symlink refused"
install -d -m 0755 -o other /var/tmp/theirs; refused guard_dir /var/tmp/theirs 0; ok "directory of another account refused"
mkdir -m 0775 /var/tmp/gw; chmod 0775 /var/tmp/gw; refused guard_dir /var/tmp/gw 0; ok "group-writable directory refused"
runuser -u other -- mkdir -m 0755 /var/tmp/herd-iso
refused guard_root_dir /var/tmp/herd-iso; ok "guard_root_dir refuses a directory another account created first"
accepted guard_root_dir /var/tmp/fresh; [ "$(stat -c '%u %a' /var/tmp/fresh)" = "0 755" ] && ok "guard_root_dir creates root:root 0755" || fail "mode of the new directory"

echo "== 2. Herd packages =="
export GNUPGHOME; GNUPGHOME="$(mktemp -d)"
gpg -q --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Test Herd <t@example.invalid>' rsa2048 sign never 2>/dev/null
gpg -q --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Other <o@example.invalid>' rsa2048 sign never 2>/dev/null
P=/tmp/proj; mkdir -p "$P/keys"
gpg --armor --export 'Test Herd' > "$P/keys/RPM-GPG-KEY-capivaraos-herd"
cp "$P/keys/RPM-GPG-KEY-capivaraos-herd" "$P/keys/RPM-GPG-KEY-capivaraos-herd-reserve"
dnf -q download --destdir /tmp/dl zstd >/dev/null 2>&1
mk(){ # mk DIR NAME signer|none
    mkdir -p "$1"; cp /tmp/dl/zstd-*.rpm "$1/capivaraos-herd-$2.rpm"
    case "$3" in none) rpmsign --delsign "$1/capivaraos-herd-$2.rpm" >/dev/null 2>&1 ;;
                 *) rpmsign --define "_gpg_name $3" --resign "$1/capivaraos-herd-$2.rpm" >/dev/null 2>&1 ;; esac
    chmod 0644 "$1"/*.rpm; chmod 0755 "$1"; }
mk /var/tmp/r-ok a 'Test Herd'; accepted guard_herd_rpms /var/tmp/r-ok "$P"; ok "signed Herd packages accepted"
mk /var/tmp/r-uns a none; refused guard_herd_rpms /var/tmp/r-uns "$P"; ok "unsigned package refused"
mk /var/tmp/r-wrong a 'Other'; refused guard_herd_rpms /var/tmp/r-wrong "$P"; ok "package signed by another key refused"
mk /var/tmp/r-mix a 'Test Herd'; mk /var/tmp/r-mix b none; refused guard_herd_rpms /var/tmp/r-mix "$P"; ok "one unsigned package among signed ones refused"
mk /var/tmp/r-bad a 'Test Herd'
printf '\0' | dd of=/var/tmp/r-bad/capivaraos-herd-a.rpm bs=1 seek=$(( $(stat -c%s /var/tmp/r-bad/capivaraos-herd-a.rpm) - 100 )) conv=notrunc 2>/dev/null
refused guard_herd_rpms /var/tmp/r-bad "$P"; ok "tampered package refused"
mk /var/tmp/r-ow a 'Test Herd'; chmod 0666 /var/tmp/r-ow/capivaraos-herd-a.rpm; refused guard_herd_rpms /var/tmp/r-ow "$P"; ok "other-writable package file refused"
mkdir -m 0755 /var/tmp/r-empty; refused guard_herd_rpms /var/tmp/r-empty "$P"; ok "directory with no Herd package refused"
mk /var/tmp/r-name a none; mv /var/tmp/r-name/capivaraos-herd-a.rpm "/var/tmp/r-name/capivaraos-herd-a digests signatures OK.rpm"
refused guard_herd_rpms /var/tmp/r-name "$P"; ok "unsigned package named to look like a pass refused"
# Under set -e and outside a test, a refusal still prints its reason.
( set -e; guard_check_rpms "$FK" -- /var/tmp/r-ok/capivaraos-herd-a.rpm ) >/tmp/g.log 2>&1 && fail "wrong key accepted under set -e"
grep -q REFUSED /tmp/g.log && grep -q ERROR /tmp/g.log && ok "under set -e a refusal prints REFUSED and ERROR" || { cat /tmp/g.log; fail "no message under set -e"; }

echo "== 2b. checked copy =="
accepted guard_stage_herd /var/tmp/r-ok /var/tmp/stage1 "$P"
[ "$(stat -c '%u %a' /var/tmp/stage1)" = "0 755" ] && [ -f /var/tmp/stage1/repodata/repomd.xml ] && ok "copy is root's 0755 and indexed" || fail "copy owner/index"
mk /var/tmp/r-other a 'Test Herd'; cp /tmp/dl/zstd-*.rpm /var/tmp/r-other/; chmod 0644 /var/tmp/r-other/*.rpm
refused guard_stage_herd /var/tmp/r-other /var/tmp/stage2 "$P"; ok "non-Herd package in the input refused"
mk /var/tmp/r-sub a 'Test Herd'; mkdir -m 0755 /var/tmp/r-sub/x; cp /var/tmp/r-ok/capivaraos-herd-a.rpm /var/tmp/r-sub/x/capivaraos-herd-z.rpm
refused guard_stage_herd /var/tmp/r-sub /var/tmp/stage3 "$P"; ok "package in a subdirectory refused"
refused guard_stage_herd /var/tmp/r-uns /var/tmp/stage4 "$P"; ok "unsigned package refused in the copy"
[ ! -e /var/tmp/stage4 ] && ok "copy removed after a refusal" || fail "copy left after a refusal"
grep -q "  capivaraos-herd-a.rpm$" /var/tmp/stage1.sha256 && ok "hashes of the copy written next to it" || fail "no hash list"
# A symlink to a root-only file, and a FIFO, are refused and never read
# (the link is made in a directory that guard_herd_rpms already passed, as a
# swap during the copy would leave it).
echo SECRET > /root/secret; chmod 0600 /root/secret
mk /var/tmp/r-link a 'Test Herd'
guard_herd_rpms() { :; }   # stands in for a swap after that check
ln -s /root/secret /var/tmp/r-link/capivaraos-herd-b.rpm
refused guard_stage_herd /var/tmp/r-link /var/tmp/stage5 "$P"
[ ! -e /var/tmp/stage5 ] && ! grep -rqs SECRET /var/tmp/stage5* && ok "symlink to a root-only file refused, nothing copied" || fail "symlink followed"
rm -f /var/tmp/r-link/capivaraos-herd-b.rpm; mkfifo -m 0644 /var/tmp/r-link/capivaraos-herd-c.rpm
refused timeout 20 bash -c '. /src/tools/build-guards.sh; guard_herd_rpms() { :; }; guard_stage_herd /var/tmp/r-link /var/tmp/stage6 /tmp/proj'
[ ! -e /var/tmp/stage6 ] && ok "FIFO refused without hanging" || fail "FIFO"
. /src/tools/build-guards.sh
HERD_TEST_UNSIGNED=1 accepted guard_herd_rpms /var/tmp/r-uns "$P"; grep -q 'NOT signature-checked' /tmp/g.log && ok "HERD_TEST_UNSIGNED=1 accepts unsigned, with a warning" || fail "test-mode warning"
install -d -m 0755 -o other /var/tmp/r-theirs; cp /var/tmp/r-ok/*.rpm /var/tmp/r-theirs/
HERD_TEST_UNSIGNED=1 refused guard_herd_rpms /var/tmp/r-theirs "$P"; ok "HERD_TEST_UNSIGNED=1 still checks the owner"
SUDO_UID="$(id -u other)" accepted guard_herd_rpms /var/tmp/r-theirs "$P"; ok "directory of the sudo user accepted"

echo "== 3. Fedora packages =="
cp /tmp/dl/zstd-*.rpm "/tmp/x-1.0^20250101git-1.fc45.x86_64.rpm"; cp /tmp/dl/zstd-*.rpm "/tmp/y-1.0~rc1-1.fc45.x86_64.rpm"
accepted guard_check_rpms "$FK" -- "/tmp/x-1.0^20250101git-1.fc45.x86_64.rpm" "/tmp/y-1.0~rc1-1.fc45.x86_64.rpm"; ok "Fedora file names with ^ and ~ accepted"
dnf -q download --destdir /tmp/fed bash coreutils >/dev/null 2>&1
accepted guard_check_rpms "$FK" -- /tmp/fed/*.rpm; ok "Fedora packages accepted with the Fedora key"
refused guard_check_rpms "$P/keys/RPM-GPG-KEY-capivaraos-herd" -- /tmp/fed/*.rpm; ok "Fedora packages refused without the Fedora key"
rpmkeys --list 2>/dev/null | grep -q 'Test Herd' && fail "the system keyring was changed" || ok "system rpm keyring unchanged"

echo; echo "== RESULT: build guards OK (directories, Herd signatures, test mode, Fedora signatures) =="
EOS
