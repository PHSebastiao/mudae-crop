#!/usr/bin/env bash
# linux-emit-ir.sh <out-dir>
#
# Gera no Linux os shards LLVM IR de x86_64-pc-windows-msvc do compilador Blood
# preso em toolchain/blood/versions.env. O job Windows compila esses shards com
# clang/lld-link (bootstrap.ps1) e produz o blood.exe.
#
# Etapas:
#   1. baixa o codigo-fonte do Blood no commit preso;
#   2. baixa e confere o SHA-256 do seed Linux de versions.env;
#   3. monta o workspace minimo de bootstrap (tools/stage-bootstrap-ws.sh);
#   4. compila o stage 1 com o seed a partir do commit preso;
#   5. emite o IR Windows com o stage 1.
set -euo pipefail
LC_ALL=C
export LC_ALL

die() {
    printf 'linux-emit-ir: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'usage: %s <out-dir>\n' "$0" >&2
    exit 2
}

[ $# -eq 1 ] || usage
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=versions.env
. "$here/versions.env"

for name in BLOOD_COMMIT BLOOD_VERSION BLOOD_SEED_TAG BLOOD_SEED_SHA256_LINUX_X86_64; do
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

for tool in git curl tar awk; do
    command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done
command -v clang >/dev/null 2>&1 || die "clang not found on PATH (Blood needs Clang 16+)"

out_arg=$1
out_parent=$(dirname -- "$out_arg")
mkdir -p -- "$out_parent"
out_dir=$(CDPATH='' cd -- "$out_parent" && pwd)/$(basename -- "$out_arg")

work=${BLOOD_WORK_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/blood-g1}
mkdir -p -- "$work"
work=$(CDPATH='' cd -- "$work" && pwd)

# 1. Blood source at the pinned commit.
src=${BLOOD_SOURCE_DIR:-$work/blood-src}
if [ -n "${BLOOD_SOURCE_DIR:-}" ]; then
    [ -d "$src" ] || die "BLOOD_SOURCE_DIR does not exist: $src"
else
    if [ ! -d "$src/.git" ] || [ "$(git -C "$src" rev-parse HEAD 2>/dev/null || true)" != "$BLOOD_COMMIT" ]; then
        rm -rf -- "$src"
        mkdir -p -- "$src"
        git -C "$src" init -q
        git -C "$src" remote add origin https://github.com/anomalyco/blood.git
        git -C "$src" -c core.autocrlf=false -c core.eol=lf -c core.symlinks=false \
            fetch --depth 1 origin "$BLOOD_COMMIT" ||
            die "cannot fetch Blood commit $BLOOD_COMMIT"
        git -C "$src" -c core.autocrlf=false -c core.eol=lf -c core.symlinks=false \
            checkout -q FETCH_HEAD ||
            die "cannot check out Blood commit $BLOOD_COMMIT"
    fi
fi

actual_commit=$(git -C "$src" rev-parse HEAD 2>/dev/null || true)
[ "$actual_commit" = "$BLOOD_COMMIT" ] ||
    die "Blood source HEAD '$actual_commit' does not match pinned commit '$BLOOD_COMMIT'"

src_version=$(awk '
    $1 == "pub" && $2 == "const" && $3 ~ /^BLOOD_VERSION_(MAJOR|MINOR|PATCH):$/ {
        v = $6
        sub(/u16$/, "", v)
        a[$3] = v
        n++
    }
    END {
        if (n != 3) exit 1
        print a["BLOOD_VERSION_MAJOR:"] "." a["BLOOD_VERSION_MINOR:"] "." a["BLOOD_VERSION_PATCH:"]
    }
' "$src/compiler/ir/version.blood") || die "cannot read compiler/ir/version.blood"
[ "$src_version" = "$BLOOD_VERSION" ] ||
    die "pinned version $BLOOD_VERSION != Blood source version $src_version"

# 2. Pinned Linux seed compiler.
seed_dir=$work/seed
seed_bin=$seed_dir/blood
# Seed is the previous release (upstream seed.json): version comes from the tag.
archive_name="blood-${BLOOD_SEED_TAG#v}-linux-x86_64.tar.gz"
archive=$seed_dir/$archive_name
mkdir -p -- "$seed_dir"
if [ ! -f "$archive" ] || [ "$(sha256_of "$archive")" != "$BLOOD_SEED_SHA256_LINUX_X86_64" ]; then
    rm -f -- "$archive" "$archive.part"
    url="https://github.com/anomalyco/blood/releases/download/$BLOOD_SEED_TAG/$archive_name"
    echo "linux-emit-ir: downloading $url"
    curl -fsSL --retry 3 --retry-delay 5 -o "$archive.part" "$url" ||
        die "cannot download seed archive $url"
    actual_sha=$(sha256_of "$archive.part")
    if [ "$actual_sha" != "$BLOOD_SEED_SHA256_LINUX_X86_64" ]; then
        rm -f -- "$archive.part"
        die "seed archive SHA-256 mismatch: got $actual_sha, expected $BLOOD_SEED_SHA256_LINUX_X86_64"
    fi
    mv -- "$archive.part" "$archive"
fi
if [ -d "$seed_dir/std-store" ] && [ ! -L "$seed_dir/std-store" ]; then
    chmod -R u+rwX "$seed_dir/std-store" 2>/dev/null || true
fi
rm -rf -- "$seed_dir/std-store" "$seed_bin" "$seed_dir/blood-dev"
tar -xzf "$archive" -C "$seed_dir" || die "cannot extract seed archive $archive"
chmod +x "$seed_bin"
if [ -d "$seed_dir/std-store" ] && [ ! -L "$seed_dir/std-store" ]; then
    chmod -R u+rwX "$seed_dir/std-store" 2>/dev/null || true
fi
seed_version=$(BLOOD_TOOLCHAIN=local "$seed_bin" --version | head -n 1)
echo "linux-emit-ir: seed $seed_version"

# 3. Minimal bootstrap workspace (std + compiler + compiler/package.blood closure).
ws=$work/bootstrap-ws
rm -rf -- "$ws"
sh "$src/tools/stage-bootstrap-ws.sh" "$ws" "$src" ||
    die "cannot stage bootstrap workspace"

# 4. Stage 1: the seed builds the compiler from the pinned commit.
stage1=$work/blood-stage1
rm -rf -- "$work/stage1-store" "$work/emit-store"
rm -f -- "$stage1"
echo "linux-emit-ir: building stage 1 from $BLOOD_COMMIT"
(
    cd "$ws"
    unset BLOOD_DB B2_DB B2_STD_STORE BLOOD_QUERY_V2 B2_QUERY_V2 || true
    export BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 BLOOD_CALLS=off NO_COLOR=1
    "$seed_bin" --db "$work/stage1-store" build blood.drive.main -o "$stage1"
) || die "seed failed to build stage 1"
[ -x "$stage1" ] || die "stage 1 binary was not produced"
stage1_version=$("$stage1" --version | head -n 1)
case "$stage1_version" in
    "blood $BLOOD_VERSION "* | "blood $BLOOD_VERSION") ;;
    *) die "stage 1 reports '$stage1_version', expected blood $BLOOD_VERSION" ;;
esac
echo "linux-emit-ir: stage 1 $stage1_version"

# 5. Stage 1 emits Windows x86-64 LLVM IR for blood.drive.main.
rm -rf -- "$out_dir"
mkdir -p -- "$out_dir"
echo "linux-emit-ir: emitting x86_64-pc-windows-msvc IR to $out_dir"
(
    cd "$ws"
    unset BLOOD_DB B2_DB B2_STD_STORE BLOOD_QUERY_V2 B2_QUERY_V2 || true
    export BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 BLOOD_CALLS=off NO_COLOR=1
    "$stage1" --db "$work/emit-store" build --emit-ir \
        --target x86_64-pc-windows-msvc blood.drive.main -o "$out_dir"
) || die "stage 1 failed to emit Windows IR"

[ -f "$out_dir/MANIFEST.txt" ] || die "emitted IR has no MANIFEST.txt"
[ -f "$out_dir/bootstrap.ps1" ] || die "emitted IR has no bootstrap.ps1"
[ -f "$out_dir/blood0.res" ] || die "emitted IR has no blood0.res"
grep -qx 'target: x86_64-pc-windows-msvc' "$out_dir/MANIFEST.txt" ||
    die "MANIFEST.txt target is not x86_64-pc-windows-msvc"
shards=$(grep -cE '^[0-9]{4}-[^ ]+\.ll [0-9]' "$out_dir/MANIFEST.txt" || true)
[ "${shards:-0}" -gt 0 ] || die "MANIFEST.txt lists no .ll shards"
native=$(grep -cE '^native-src: ' "$out_dir/MANIFEST.txt" || true)
ir_bytes=$(find "$out_dir" -maxdepth 1 -type f -name '*.ll' -print0 | xargs -0 cat | wc -c | tr -d ' ')

printf 'blood-g1 linux: version=%s commit=%s seed=%s target=x86_64-pc-windows-msvc shards=%s native_sources=%s ir_bytes=%s\n' \
    "$BLOOD_VERSION" "$BLOOD_COMMIT" "$BLOOD_SEED_TAG" "$shards" "${native:-0}" "$ir_bytes"
