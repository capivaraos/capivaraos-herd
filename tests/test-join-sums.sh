#!/bin/bash
# =============================================================================
# Test of tools/join-sums.sh, on small stand-in image files in a temporary
# directory. Checks that a complete set is joined into a sorted SHA256SUMS of
# four lines, and that each of these is refused, writing nothing:
#   missing architecture, different versions, a build from another commit,
#   a duplicate line, a stale SHA256SUMS or SHA256SUMS.asc, a changed image,
#   an extra image, images of another version, a path in a file name, a
#   short commit, a SOURCE naming the wrong architecture, different Herd
#   packages, no package or key lines.
# Usage (from the repository root): ./tests/test-join-sums.sh
# =============================================================================
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JOIN="$PROJECT_DIR/tools/join-sums.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
C=0123456789abcdef0123456789abcdef01234567
OTHER=89abcdef0123456789abcdef0123456789abcdef
fail() { echo "  [FAIL] $*"; exit 1; }
ok() { echo "  [OK] $*"; }

# mkset DIR: a complete, valid set for version 2.0.1 at commit $C.
mkset() {
    rm -rf "$1"; mkdir -p "$1"
    local a
    for a in x86_64 aarch64; do
        ( cd "$1"
          echo "qcow2 $a" > "CapivaraOS-HERD-2.0.1-$a.qcow2"
          echo "iso $a" > "CapivaraOS-HERD-2.0.1-$a.installer.iso"
          sha256sum "CapivaraOS-HERD-2.0.1-$a.qcow2" "CapivaraOS-HERD-2.0.1-$a.installer.iso" > "SHA256SUMS.$a"
          printf 'version 2.0.1\narch %s\ncommit %s\n' "$a" "$C" > "SOURCE.$a"
          printf 'herd-rpm %s  capivaraos-herd-branding-2.0.1-1.fc45.herd.noarch.rpm\nkey %s keys/RPM-GPG-KEY-capivaraos-herd\n' \
              "$(printf a%.0s {1..64})" "$(printf b%.0s {1..64})" >> "SOURCE.$a" )
    done
}
# refused NAME SETUP: builds a set, applies SETUP to it, expects a refusal
# and no SHA256SUMS written.
refused() {
    local d="$T/$1"; mkset "$d"; ( cd "$d"; eval "$2" )
    if "$JOIN" "$d" "${3:-$C}" >"$T/out" 2>&1; then cat "$T/out"; fail "$1: accepted"; fi
    grep -q REFUSED "$T/out" || { cat "$T/out"; fail "$1: no REFUSED message"; }
    [ "$1" = stale ] || [ "$1" = stale-asc ] || [ ! -e "$d/SHA256SUMS" ] || fail "$1: SHA256SUMS written"
    [ ! -e "$d/SHA256SUMS.new" ] || fail "$1: SHA256SUMS.new left behind"
    ok "$1 refused: $(grep REFUSED "$T/out" | head -1 | cut -c10-80)"
}

echo "== join-sums =="
mkset "$T/good"
"$JOIN" "$T/good" "$C" >/dev/null || fail "complete set refused"
[ "$(grep -c '' "$T/good/SHA256SUMS")" -eq 4 ] || fail "SHA256SUMS does not have 4 lines"
( cd "$T/good" && sha256sum --quiet -c SHA256SUMS ) || fail "joined SHA256SUMS does not verify"
[ "$(awk '{print $2}' "$T/good/SHA256SUMS")" = "$(awk '{print $2}' "$T/good/SHA256SUMS" | sort)" ] || fail "not sorted"
ok "complete set joined: 4 lines, sorted, verifies"

refused missing-arch  'rm SOURCE.aarch64 SHA256SUMS.aarch64 CapivaraOS-HERD-2.0.1-aarch64.*'
refused version       'sed -i s/2.0.1/2.0.2/ SOURCE.aarch64'
refused commit        "sed -i 's/^commit .*/commit $OTHER/' SOURCE.aarch64"
refused duplicate     'head -1 SHA256SUMS.x86_64 >> SHA256SUMS.x86_64'
refused stale         'echo old > SHA256SUMS'
refused stale-asc     'echo old > SHA256SUMS.asc'
refused changed-image 'echo changed >> CapivaraOS-HERD-2.0.1-aarch64.qcow2'
refused extra-image   'echo x > CapivaraOS-HERD-2.0.0-x86_64.qcow2'
refused path-in-name  'sed -i "s#  Capi#  ./Capi#" SHA256SUMS.x86_64'
refused wrong-arch    'sed -i s/aarch64/x86_64/ SOURCE.aarch64'
refused other-herd-rpm "sed -i 's/^herd-rpm a/herd-rpm c/' SOURCE.aarch64"
refused no-inputs     "sed -i '/^herd-rpm\\|^key/d' SOURCE.x86_64 SOURCE.aarch64"
refused short-commit  ':' "${C:0:7}"
refused other-version-images 'for a in x86_64 aarch64; do mv CapivaraOS-HERD-2.0.1-$a.qcow2 CapivaraOS-HERD-2.0.2-$a.qcow2; done'

echo; echo "== RESULT: join-sums OK =="
