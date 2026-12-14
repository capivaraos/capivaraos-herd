# shellcheck shell=bash
# =============================================================================
# Guards shared by build.sh and build-iso.sh. Source it; do not run it.
# =============================================================================
# The image builds run as root and take every package from their input
# directories, so they check, before using them:
#   * directories: not a symlink, owned by an expected user, not writable by
#     group or others (/var/tmp lets any local account create a directory
#     there first);
#   * packages: signed by a key the build trusts, checked with a private rpm
#     keyring, so the host's own rpm keyring is neither used nor changed;
#   * the Herd packages are copied first into a directory of the account
#     running the build (root, in a release), and checked and used only
#     there, so the input directory cannot change them after the check.
#
# HERD_TEST_UNSIGNED=1 accepts unsigned Herd packages, for test builds only.
# Fedora packages are always checked. release-build.sh refuses the variable.
# =============================================================================

guard_die() { echo "ERROR: $*" >&2; exit 1; }

# guard_dir DIR UID...: DIR must exist, be a real directory owned by one of
# the given numeric user ids, and not be writable by group or others.
guard_dir() {
    local d="$1"; shift
    [ ! -L "$d" ] || guard_die "$d is a symlink; refusing to use it."
    [ -d "$d" ] || guard_die "$d is not a directory."
    local owner; owner="$(stat -c %u "$d")"
    local ok=0 u
    for u in "$@"; do [ "$owner" = "$u" ] && ok=1; done
    [ "$ok" = 1 ] || guard_die "$d is owned by uid ${owner}, expected uid $*; refusing to use it."
    [ -z "$(find "$d" -maxdepth 0 -perm /022)" ] \
        || guard_die "$d is writable by group or others; refusing to use it."
}

# guard_root_dir DIR: creates DIR as root, mode 0755, when it does not exist,
# then requires it to be owned by root. mkdir fails if another account
# created it in between, and the check below then refuses it.
guard_root_dir() {
    [ -e "$1" ] || [ -L "$1" ] || mkdir -m 0755 "$1" || guard_die "cannot create $1."
    guard_dir "$1" 0
}

# guard_input_uids: uids allowed to own the local Herd package directory:
# root and the user who ran sudo.
guard_input_uids() {
    echo 0
    [ -n "${SUDO_UID:-}" ] && echo "$SUDO_UID"
    [ -z "${SUDO_UID:-}" ] && [ "$(id -u)" != 0 ] && id -u
    return 0
}

# guard_fedora_key RELEASEVER: path of the Fedora release key on this host.
guard_fedora_key() {
    local k
    for k in "/usr/share/pki/rpm-gpg/RPM-GPG-KEY-fedora-$1-primary" \
             "/etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-$1-primary"; do
        [ -f "$k" ] && { echo "$k"; return 0; }
    done
    guard_die "Fedora $1 key not found (install fedora-gpg-keys)."
}

# guard_check_rpms KEYFILES... -- RPMS...: every RPM must carry a
# valid signature from one of the key files. Prints one line per refusal and
# fails if there is any.
guard_check_rpms() {
    local keys=() rpms=() seen=0 a
    for a in "$@"; do
        if [ "$a" = -- ]; then seen=1; continue; fi
        if [ "$seen" = 0 ]; then keys+=("$a"); else rpms+=("$a"); fi
    done
    [ "${#rpms[@]}" -gt 0 ] || guard_die "no packages to check."
    local kr; kr="$(mktemp -d)"
    for a in "${keys[@]}"; do
        rpmkeys --root "$kr" --import "$a" || { rm -rf "$kr"; guard_die "cannot import key $a."; }
    done
    # The whole output line must match, with a zero exit status: the output
    # starts with the file name, which may itself contain the text "OK".
    local bad=0 out rc
    for a in "${rpms[@]}"; do
        if [[ ! "$(basename -- "$a")" =~ ^[A-Za-z0-9._+~^-]+\.rpm$ ]]; then
            echo "REFUSED: unexpected file name: $a" >&2; bad=1; continue
        fi
        rc=0; out="$(rpmkeys --root "$kr" -K -- "$a" 2>&1)" || rc=$?
        if [ "$rc" -ne 0 ] || [ "$out" != "$a: digests signatures OK" ]; then
            echo "REFUSED: $out" >&2; bad=1
        fi
    done
    rm -rf "$kr"
    [ "$bad" = 0 ] || guard_die "packages without a valid signature from a trusted key (listed above)."
}

# guard_herd_keys PROJECT_DIR: the two Herd public keys shipped in keys/.
guard_herd_keys() {
    echo "$1/keys/RPM-GPG-KEY-capivaraos-herd"
    echo "$1/keys/RPM-GPG-KEY-capivaraos-herd-reserve"
}

# guard_stage_herd SRC DEST PROJECT_DIR: copies the capivaraos-herd-*.rpm of
# SRC (owner and mode checked by guard_herd_rpms first) into a new DEST of the
# account running the build, refusing any other package in SRC, then checks
# every signature in DEST and indexes DEST with createrepo_c. Builds read
# only DEST.
guard_stage_herd() {
    local src="$1" dest="$2" p="$3"
    guard_herd_rpms "$src" "$p" >/dev/null
    local others
    others="$(find "$src" -mindepth 1 -name '*.rpm' ! -path "$src/capivaraos-herd-*.rpm" -print | head -5)"
    [ -z "$others" ] || guard_die "$src holds packages that are not Herd packages: $others"
    others="$(find "$src" -mindepth 2 -name '*.rpm' -print | head -5)"
    [ -z "$others" ] || guard_die "$src holds packages in subdirectories: $others"
    rm -rf "$dest"
    # Private (0700) until every check has passed; removed on any refusal.
    mkdir -m 0700 "$dest" || guard_die "cannot create $dest."
    guard_dir "$dest" "$(id -u)"
    # Each file is opened without following a symlink (O_NOFOLLOW) and must
    # be a regular file once open, so a file swapped for a link or a FIFO
    # while copying is refused, not read.
    python3 -I - "$src" "$dest" <<'PY' || { rm -rf "$dest"; guard_die "cannot copy the Herd packages from $src."; }
import glob, os, stat, sys
src, dest = sys.argv[1], sys.argv[2]
names = sorted(os.path.basename(f) for f in glob.glob(os.path.join(src, "capivaraos-herd-*.rpm")))
if not names:
    sys.exit(f"no capivaraos-herd-*.rpm in {src}")
for n in names:
    fd = os.open(os.path.join(src, n), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            sys.exit(f"{n} is not a regular file")
        out = os.open(os.path.join(dest, n),
                      os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(out, "wb") as o:
            while chunk := os.read(fd, 1 << 20):
                o.write(chunk)
    finally:
        os.close(fd)
PY
    [ -z "$(find "$dest" -mindepth 1 ! -type f -print -quit)" ] \
        || { rm -rf "$dest"; guard_die "$dest holds something that is not a regular file."; }
    local rpms=(); mapfile -t rpms < <(find "$dest" -maxdepth 1 -type f -name '*.rpm' | sort)
    if [ "${HERD_TEST_UNSIGNED:-}" = 1 ]; then
        echo "WARNING: HERD_TEST_UNSIGNED=1: Herd packages are NOT signature-checked. Test build only." >&2
    else
        local keys=(); mapfile -t keys < <(guard_herd_keys "$p")
        ( guard_check_rpms "${keys[@]}" -- "${rpms[@]}" ) \
            || { rm -rf "$dest"; guard_die "Herd package signatures refused (listed above)."; }
    fi
    chmod 0644 "${rpms[@]}"
    createrepo_c -q "$dest" >/dev/null || { rm -rf "$dest"; guard_die "createrepo_c failed in $dest."; }
    chmod 0755 "$dest"
    # The hashes of what the build uses, for SOURCE.<arch>.
    ( cd "$dest" && sha256sum capivaraos-herd-*.rpm ) > "$dest.sha256"
    echo "    ${#rpms[@]} Herd packages copied to ${dest} and checked."
}

# guard_herd_rpms DIR PROJECT_DIR: checks the local Herd package directory:
# owner and mode, no symlink and no file writable by group or others in it,
# and the signature of every capivaraos-herd-* package (skipped with
# HERD_TEST_UNSIGNED=1).
guard_herd_rpms() {
    local d="$1" p="$2" uids
    mapfile -t uids < <(guard_input_uids)
    guard_dir "$d" "${uids[@]}"
    [ -z "$(find "$d" -mindepth 1 \( -perm /022 -o -type l \) -print -quit)" ] \
        || guard_die "$d holds a symlink or a file writable by group or others."
    local rpms=()
    mapfile -t rpms < <(find "$d" -maxdepth 1 -type f -name 'capivaraos-herd-*.rpm' | sort)
    [ "${#rpms[@]}" -gt 0 ] || guard_die "no capivaraos-herd-*.rpm in $d."
    if [ "${HERD_TEST_UNSIGNED:-}" = 1 ]; then
        echo "WARNING: HERD_TEST_UNSIGNED=1: Herd packages in $d are NOT signature-checked. Test build only." >&2
        return 0
    fi
    local keys=(); mapfile -t keys < <(guard_herd_keys "$p")
    guard_check_rpms "${keys[@]}" -- "${rpms[@]}"
    echo "    ${#rpms[@]} Herd packages in $d: signatures OK."
}
