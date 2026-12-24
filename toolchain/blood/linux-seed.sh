#!/usr/bin/env bash
# linux-seed.sh <dest-dir>
#
# Instala o compilador Blood do release Linux preso em versions.env (seed
# BLOOD_SEED_TAG, o bootstrap do pin atual),
# conferindo o SHA-256, e imprime no stdout o caminho do binário `blood`.
# É o seed de bootstrap da construção (linux-build.sh e linux-emit-ir.sh), não
# o compilador do dia a dia no CI: o CI usa o artefato blood-linux-x86_64
# construído do commit preso em versions.env.
set -euo pipefail
LC_ALL=C
export LC_ALL

die() {
    printf 'linux-seed: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'usage: %s <dest-dir>\n' "$0" >&2
    exit 2
}

[ $# -eq 1 ] || usage
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=versions.env
. "$here/versions.env"

for name in BLOOD_SEED_TAG BLOOD_SEED_SHA256_LINUX_X86_64; do
    eval "val=\${$name:-}"
    [ -n "$val" ] || die "versions.env missing $name"
done

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{ print $1 }'
    else
        die "missing sha256sum/shasum"
    fi
}

command -v curl >/dev/null 2>&1 || die "missing required tool: curl"
command -v tar >/dev/null 2>&1 || die "missing required tool: tar"

dest=$1
mkdir -p -- "$dest"
# The seed is the previous release (upstream seed.json), so its version is
# derived from the seed tag, not from the pinned BLOOD_VERSION.
seed_version=${BLOOD_SEED_TAG#v}
archive="$dest/blood-$seed_version-linux-x86_64.tar.gz"
url="https://github.com/anomalyco/blood/releases/download/$BLOOD_SEED_TAG/blood-$seed_version-linux-x86_64.tar.gz"

if [ ! -f "$archive" ] || [ "$(sha256_of "$archive")" != "$BLOOD_SEED_SHA256_LINUX_X86_64" ]; then
    rm -f -- "$archive" "$archive.part"
    echo "linux-seed: downloading $url" >&2
    curl -fsSL --retry 3 --retry-delay 5 -o "$archive.part" "$url" ||
        die "cannot download seed archive $url"
    actual_sha=$(sha256_of "$archive.part")
    if [ "$actual_sha" != "$BLOOD_SEED_SHA256_LINUX_X86_64" ]; then
        rm -f -- "$archive.part"
        die "seed archive SHA-256 mismatch: got $actual_sha, expected $BLOOD_SEED_SHA256_LINUX_X86_64"
    fi
    mv -- "$archive.part" "$archive"
fi

if [ -d "$dest/std-store" ] && [ ! -L "$dest/std-store" ]; then
    chmod -R u+rwX "$dest/std-store" 2>/dev/null || true
fi
rm -rf -- "$dest/blood" "$dest/blood-dev" "$dest/std-store"
tar -xzf "$archive" -C "$dest" || die "cannot extract seed archive $archive"
chmod +x "$dest/blood"

# BLOOD_TOOLCHAIN=local: the seed is the previous release and must not let a
# pinned workspace.blood in the caller's cwd trigger toolchain auto-install.
version=$(BLOOD_TOOLCHAIN=local "$dest/blood" --version | head -n 1)
case "$version" in
    "blood $seed_version"* | "blood $seed_version") ;;
    *) die "seed reports '$version', expected blood $seed_version" ;;
esac

printf '%s\n' "$dest/blood"
