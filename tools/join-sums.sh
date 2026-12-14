#!/bin/bash
# =============================================================================
# Joins the per-architecture checksums of a Herd release into SHA256SUMS.
# =============================================================================
# release-build.sh runs once per architecture and writes, in out/:
#   CapivaraOS-HERD-<version>-<arch>.qcow2
#   CapivaraOS-HERD-<version>-<arch>.installer.iso
#   SHA256SUMS.<arch>   SOURCE.<arch>
# Copy both sets into one directory, then run:
#   tools/join-sums.sh <dir> <commit of the release tag>
# It writes <dir>/SHA256SUMS only if:
#   * there is no SHA256SUMS or SHA256SUMS.asc in <dir> yet (no stale file);
#   * SOURCE.x86_64 and SOURCE.aarch64 name their own architecture, the same
#     version and the given commit, and the same Herd packages and keys;
#   * each SHA256SUMS.<arch> lists exactly its two images, by plain name;
#   * every image hashes, here, to the value listed;
#   * <dir> holds no other CapivaraOS-HERD-* file.
# Signing SHA256SUMS is a separate step, done after this one.
# =============================================================================
set -euo pipefail
export LC_ALL=C
ARCHES=(x86_64 aarch64)

die() { echo "REFUSED: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "Usage: $0 <dir> <commit>" >&2; exit 2; }
DIR="$1"; COMMIT="$2"
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "the commit must be a full 40-character hash."
[ -d "$DIR" ] && [ ! -L "$DIR" ] || die "$DIR is not a directory."
cd "$DIR"

for f in SHA256SUMS SHA256SUMS.asc; do
    [ ! -e "$f" ] && [ ! -L "$f" ] || die "$DIR/$f already exists; move it away (stale file?)."
done

field() { awk -v k="$1" '$1==k{print $2}' "$2"; }

VERSION=""
expected=()
for a in "${ARCHES[@]}"; do
    src="SOURCE.$a"; sums="SHA256SUMS.$a"
    [ -f "$src" ] && [ ! -L "$src" ] || die "$src is missing."
    [ -f "$sums" ] && [ ! -L "$sums" ] || die "$sums is missing."
    [ "$(field arch "$src")" = "$a" ] || die "$src does not name architecture $a."
    [ "$(field commit "$src")" = "$COMMIT" ] \
        || die "$src was built from commit $(field commit "$src"), not $COMMIT."
    v="$(field version "$src")"
    [[ "$v" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "$src has no valid version."
    [ -z "$VERSION" ] || [ "$v" = "$VERSION" ] || die "versions differ: $VERSION and $v."
    VERSION="$v"

    want="$(printf '%s\n' "CapivaraOS-HERD-${v}-${a}.installer.iso" "CapivaraOS-HERD-${v}-${a}.qcow2")"
    [ "$(grep -c '' "$sums")" -eq 2 ] || die "$sums must have exactly 2 lines."
    grep -qvE '^[0-9a-f]{64}  [A-Za-z0-9._-]+$' "$sums" && die "$sums has a malformed line."
    [ "$(awk '{print $2}' "$sums" | sort)" = "$want" ] \
        || die "$sums does not list exactly $(echo "$want" | tr '\n' ' ')."
    sha256sum --quiet --strict -c "$sums" || die "an image does not match $sums."
    mapfile -t -O "${#expected[@]}" expected <<< "$want"
done

# Both builds used the same Herd packages and keys.
inputs() { grep -E '^(herd-rpm|key) ' "SOURCE.$1" | sort; }
[ -n "$(inputs "${ARCHES[0]}")" ] || die "SOURCE.${ARCHES[0]} lists no Herd packages or keys."
[ "$(inputs "${ARCHES[0]}")" = "$(inputs "${ARCHES[1]}")" ] \
    || die "the two builds used different Herd packages or keys (herd-rpm/key lines of SOURCE.*)."

# No other release image may sit next to these.
mapfile -t present < <(find . -maxdepth 1 -name 'CapivaraOS-HERD-*' -printf '%f\n' | sort)
[ "$(printf '%s\n' "${present[@]}")" = "$(printf '%s\n' "${expected[@]}" | sort)" ] \
    || die "$DIR holds other CapivaraOS-HERD-* files: $(printf '%s\n' "${present[@]}" "${expected[@]}" | sort | uniq -u | tr '\n' ' ')"

cat "SHA256SUMS.${ARCHES[0]}" "SHA256SUMS.${ARCHES[1]}" | sort -k2 > SHA256SUMS.new
[ "$(awk '{print $2}' SHA256SUMS.new | sort -u | grep -c '')" -eq 4 ] || { rm -f SHA256SUMS.new; die "duplicate entries."; }
chmod 0644 SHA256SUMS.new
mv -n SHA256SUMS.new SHA256SUMS
[ ! -e SHA256SUMS.new ] || { rm -f SHA256SUMS.new; die "SHA256SUMS appeared while joining."; }

echo "==> SHA256SUMS for Herd ${VERSION}, commit ${COMMIT}:"
cat SHA256SUMS
echo "==> Next: sign it (gpg --armor --detach-sign SHA256SUMS) and run gpg --verify."
