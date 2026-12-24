#!/usr/bin/env bash
# linux-build.sh <out-dir>
#
# Constroi nativamente no Linux x86-64 o compilador Blood preso em
# toolchain/blood/versions.env, fazendo bootstrap a partir do seed oficial
# do release anterior (BLOOD_SEED_TAG) e conferindo o ponto fixo dos
# estagios auto-hospedados:
#
#   B0 = seed oficial do release anterior (so bootstrap)
#   B1 = B0 compila o fonte preso
#   B2 = B1 compila o fonte preso
#   B3 = B2 compila o fonte preso (somente se B1 != B2)
#
# Exige B1 == B2 ou B2 == B3 bit a bit. Depois sela o std-store com o
# compilador final, testa um programa Blood novo num diretorio limpo e grava em
# <out-dir>: blood (ELF x86-64), std-store/, BUILD-INFO.json e as licencas.
#
# O seed de versions.env e usado apenas aqui (e no linux-emit-ir.sh) como bootstrap da
# construcao; o CI do esqueleto consome o artefato blood-linux-x86_64 gerado por
# este script, nao o seed.
set -euo pipefail
LC_ALL=C
export LC_ALL

die() {
    printf 'linux-build: %s\n' "$*" >&2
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

for tool in git curl tar awk od python3 clang; do
    command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done
clang_version=$(clang --version | head -n 1)
clang_major=$(printf '%s\n' "$clang_version" | sed -n 's/.*clang version \([0-9][0-9]*\).*/\1/p' | head -n 1)
case "${clang_major:-}" in
    '' | *[!0-9]*) ;;
    *) [ "$clang_major" -ge 16 ] || die "Blood needs Clang 16+, found: $clang_version" ;;
esac

out_arg=$1
out_parent=$(dirname -- "$out_arg")
mkdir -p -- "$out_parent"
out_dir=$(CDPATH='' cd -- "$out_parent" && pwd)/$(basename -- "$out_arg")

work=${BLOOD_WORK_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/blood-linux}
mkdir -p -- "$work"
work=$(CDPATH='' cd -- "$work" && pwd)

# ---------------------------------------------------------------------------
# 1. Blood source at the pinned commit.
# ---------------------------------------------------------------------------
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
echo "linux-build: source commit=$BLOOD_COMMIT version=$src_version"

# ---------------------------------------------------------------------------
# 2. Official previous-release Linux seed (B0, bootstrap only).
# ---------------------------------------------------------------------------
seed_dir=$work/seed
seed_bin=$(bash "$here/linux-seed.sh" "$seed_dir") ||
    die "cannot prepare pinned Linux seed $BLOOD_SEED_TAG"
[ -x "$seed_bin" ] || die "seed binary is not executable: $seed_bin"
seed_version=$(BLOOD_TOOLCHAIN=local "$seed_bin" --version | head -n 1) ||
    die "seed --version failed"
echo "linux-build: B0 seed $seed_version"

# ---------------------------------------------------------------------------
# 3. Minimal bootstrap workspace.
# ---------------------------------------------------------------------------
ws=$work/bootstrap-ws
rm -rf -- "$ws"
sh "$src/tools/stage-bootstrap-ws.sh" "$ws" "$src" ||
    die "cannot stage bootstrap workspace"

unset_blood_env() {
    unset BLOOD_DB B2_DB B2_STD_STORE BLOOD_QUERY_V2 B2_QUERY_V2 \
        BLOOD_STD_STORE BLOOD_OBJ_CACHE BLOOD_LTO BLOOD_NO_LTO \
        BLOOD_PGO_GENERATE BLOOD_PGO_USE LLVM_PROFILE_FILE \
        BLOOD_CC B2_CC BLOOD_CPU B2_CPU BLOOD_DIRECT_LD BLOOD_NO_RELR \
        BLOOD_COMPTIME_NATIVE BLOOD_COMPTIME_DIFF BLOOD_COMPTIME_OPT \
        B2_LTO B2_NO_LTO B2_PGO_GENERATE B2_PGO_USE B2_RELEASE_CC B2_DIRECT_LD 2>/dev/null || true
}

assert_elf_x86_64() {
    path=$1
    label=$2
    [ -f "$path" ] && [ -x "$path" ] || die "$label: missing or not executable: $path"
    # shellcheck disable=SC2046
    set -- $(od -An -tu1 -N20 -- "$path")
    [ $# -ge 20 ] || die "$label: file too small to be ELF"
    [ "$1" -eq 127 ] && [ "$2" -eq 69 ] && [ "$3" -eq 76 ] && [ "$4" -eq 70 ] ||
        die "$label: missing ELF magic"
    [ "$5" -eq 2 ] || die "$label: not ELF64"
    [ "$6" -eq 1 ] || die "$label: not little-endian"
    [ "${19}" -eq 62 ] && [ "${20}" -eq 0 ] || die "$label: not x86-64 ELF"
}

run_stage() {
    label=$1
    compiler=$2
    store=$3
    out=$4
    rm -rf -- "$store"
    rm -f -- "$out"
    mkdir -p -- "$(dirname -- "$out")"
    echo "linux-build: building $label with $compiler"
    start=$(date +%s)
    (
        cd "$ws"
        unset_blood_env
        export BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 BLOOD_CALLS=off NO_COLOR=1
        "$compiler" --db "$store" build blood.drive.main -o "$out"
    ) || die "bootstrap $label failed"
    end=$(date +%s)
    elapsed=$((end - start))
    stage_seconds[$label]=$elapsed
    [ -f "$out" ] && [ -x "$out" ] || die "bootstrap $label wrote no executable at $out"
    assert_elf_x86_64 "$out" "$label"
    version=$("$out" --version | head -n 1) || die "$label --version failed"
    case "$version" in
        "blood $BLOOD_VERSION "* | "blood $BLOOD_VERSION") ;;
        *) die "$label reports '$version', expected blood $BLOOD_VERSION" ;;
    esac
    echo "linux-build: $label finished in ${elapsed}s: $version"
}

# ---------------------------------------------------------------------------
# 4. Self-hosted bootstrap stages until a byte-identical fixed point.
# ---------------------------------------------------------------------------
declare -A stage_seconds
stages_root=$work/stages
stores_root=$work/stores
rm -rf -- "$stages_root" "$stores_root"
b1=$stages_root/stage1/blood
b2=$stages_root/stage2/blood
b3=$stages_root/stage3/blood

echo "linux-build: running bootstrap stages B0 -> B1 -> B2 -> B3"
run_stage stage1 "$seed_bin" "$stores_root/store1" "$b1"
run_stage stage2 "$b1" "$stores_root/store2" "$b2"

b1_hash=$(sha256_of "$b1")
b2_hash=$(sha256_of "$b2")
b1_bytes=$(wc -c < "$b1" | tr -d ' ')
b2_bytes=$(wc -c < "$b2" | tr -d ' ')
echo "linux-build: B1: $b1_bytes bytes, sha256=$b1_hash"
echo "linux-build: B2: $b2_bytes bytes, sha256=$b2_hash"

stage3_skipped=true
stage3_seconds=0
b3_hash=$b2_hash
b3_bytes=$b2_bytes
if [ "$b1_bytes" = "$b2_bytes" ] && [ "$b1_hash" = "$b2_hash" ]; then
    echo "linux-build: fixed point B1 == B2 ($b2_hash); skipping stage 3"
    final=$b2
    fixed_point='B1 == B2'
else
    echo "linux-build: B1 != B2; running stage 3 to verify B2 == B3"
    run_stage stage3 "$b2" "$stores_root/store3" "$b3"
    b3_hash=$(sha256_of "$b3")
    b3_bytes=$(wc -c < "$b3" | tr -d ' ')
    echo "linux-build: B3: $b3_bytes bytes, sha256=$b3_hash"
    [ "$b2_bytes" = "$b3_bytes" ] && [ "$b2_hash" = "$b3_hash" ] ||
        die "fixed point failed: B2 ($b2_bytes B, $b2_hash) != B3 ($b3_bytes B, $b3_hash)"
    final=$b3
    stage3_skipped=false
    stage3_seconds=${stage_seconds[stage3]}
    fixed_point='B2 == B3'
fi
assert_elf_x86_64 "$final" 'blood'
final_version=$("$final" --version | head -n 1) || die "blood --version failed"
echo "linux-build: final blood: $final_version (fixed point: $fixed_point)"

# ---------------------------------------------------------------------------
# 5. Sealed std-store with the final compiler.
# ---------------------------------------------------------------------------
std_store=$work/std-store
rm -rf -- "$std_store"
echo "linux-build: building sealed std-store with $final"
(
    cd "$ws"
    unset_blood_env
    export BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 BLOOD_CALLS=off NO_COLOR=1
    "$final" build --std-store "$std_store"
) || die "blood build --std-store failed"
[ -s "$std_store/sysroot.k2" ] || die "sealed std-store is missing sysroot.k2"
if find "$std_store" \( -name '.blood-tmp-*' -o -name '*.pdb' \) -print | grep -q .; then
    die "sealed std-store contains a temporary or debug-symbol file"
fi
std_store_files=$(find "$std_store" -type f | wc -l | tr -d ' ')
[ "$std_store_files" -gt 0 ] || die "sealed std-store is empty"
std_store_bytes=$(find "$std_store" -type f -printf '%s\n' | awk '{ s += $1 } END { printf "%.0f\n", s + 0 }')
chmod -R u+rwX,go+rX,go-w "$std_store" || die "cannot normalize std-store permissions"
echo "linux-build: std-store: $std_store_files files, $std_store_bytes bytes"

# ---------------------------------------------------------------------------
# 6. Assemble the distribution and smoke-test it from a clean HOME.
# ---------------------------------------------------------------------------
echo "linux-build: assembling compiler distribution in $out_dir"
rm -rf -- "$out_dir"
mkdir -p -- "$out_dir"
install -m 0755 "$final" "$out_dir/blood" || die "cannot stage blood"
cp -R "$std_store" "$out_dir/std-store" || die "cannot stage std-store"
chmod -R u+rwX,go+rX,go-w "$out_dir/std-store" || die "cannot normalize std-store permissions"
for doc in LICENSE UNICODE-LICENSE.txt THIRD-PARTY-NOTICES.md; do
    if [ -f "$src/$doc" ]; then
        cp -- "$src/$doc" "$out_dir/$doc" || die "cannot stage $doc"
    fi
done

smoke_root=$work/smoke
rm -rf -- "$smoke_root"
mkdir -p -- "$smoke_root/home" "$smoke_root/tmp"
cp -R "$out_dir" "$smoke_root/compiler" || die "cannot copy distribution for smoke test"
dist_blood=$smoke_root/compiler/blood

echo "linux-build: smoke-testing a new Blood program"
cd "$smoke_root"
unset_blood_env
unset BLOOD_CALLS 2>/dev/null || true
export HOME="$smoke_root/home" TMPDIR="$smoke_root/tmp" NO_COLOR=1

dist_version=$("$dist_blood" --version | head -n 1) || die "copied blood --version failed"
case "$dist_version" in
    "blood $BLOOD_VERSION "* | "blood $BLOOD_VERSION") ;;
    *) die "copied blood reports '$dist_version', expected blood $BLOOD_VERSION" ;;
esac
echo "linux-build: blood --version: $dist_version"

"$dist_blood" new hello || die "blood new hello failed"
for file in package.blood main.blood; do
    [ -f "$smoke_root/hello/$file" ] || die "blood new hello did not create $file"
done

cd "$smoke_root/hello"
"$dist_blood" load . || die "blood load . failed"
"$dist_blood" check || die "blood check failed"
"$dist_blood" --json test > "$smoke_root/test.json" || die "blood --json test failed"
test_json=$(cat "$smoke_root/test.json")
python3 - "$smoke_root/test.json" <<'PY' || die "blood test did not pass"
import json
import sys

raw = open(sys.argv[1], encoding="utf-8").read()
test = json.loads(raw)
if test.get("ok") is not True:
    raise SystemExit(f"blood test ok is not true: {raw}")
for field in ("executed", "passed", "failed"):
    if field not in test:
        raise SystemExit(f"blood test JSON is missing {field}: {raw}")
if int(test["executed"]) < 1 or int(test["passed"]) < 1 or int(test["failed"]) != 0:
    raise SystemExit(f"blood test did not pass: {raw}")
print(f"linux-build: blood --json test: executed={test['executed']} passed={test['passed']} failed={test['failed']}")
PY

"$dist_blood" build hello.main -o hello || die "blood build hello.main failed"
assert_elf_x86_64 "$smoke_root/hello/hello" 'hello'
if ! hello_output=$(./hello); then
    die "hello exited non-zero"
fi
case "$hello_output" in
    *'hello from hello'*) ;;
    *) die "hello printed unexpected output: '$hello_output'" ;;
esac
hello_hash=$(sha256_of "$smoke_root/hello/hello")
echo "linux-build: hello: $hello_output (exit 0, sha256=$hello_hash)"

# ---------------------------------------------------------------------------
# 7. Build receipt.
# ---------------------------------------------------------------------------
blood_bytes=$(wc -c < "$out_dir/blood" | tr -d ' ')
blood_hash=$(sha256_of "$out_dir/blood")
final_hash=$(sha256_of "$final")
[ "$blood_hash" = "$final_hash" ] || die "staged blood SHA-256 differs from final compiler"

export BLOOD_VERSION BLOOD_COMMIT BLOOD_SEED_TAG BLOOD_SEED_SHA256_LINUX_X86_64
export CLANG_VERSION="$clang_version"
export STAGE_B1_BYTES="$b1_bytes" STAGE_B1_SHA256="$b1_hash"
export STAGE_B2_BYTES="$b2_bytes" STAGE_B2_SHA256="$b2_hash"
export STAGE_B3_BYTES="$b3_bytes" STAGE_B3_SHA256="$b3_hash"
export STAGE3_SKIPPED="$stage3_skipped" FIXED_POINT="$fixed_point"
export STAGE1_SECONDS="${stage_seconds[stage1]}"
export STAGE2_SECONDS="${stage_seconds[stage2]}"
export STAGE3_SECONDS="$stage3_seconds"
export BLOOD_BYTES="$blood_bytes" BLOOD_SHA256="$blood_hash"
export STD_STORE_FILES="$std_store_files" STD_STORE_BYTES="$std_store_bytes"
export SMOKE_VERSION="$dist_version" SMOKE_TEST_JSON="$test_json"
export SMOKE_HELLO_SHA256="$hello_hash" SMOKE_HELLO_OUTPUT="$hello_output"

python3 - "$out_dir/BUILD-INFO.json" <<'PY' || die "cannot write BUILD-INFO.json"
import json
import os
import sys


def env(name):
    value = os.environ.get(name)
    if value is None:
        raise SystemExit(f"missing environment variable {name}")
    return value


def env_int(name):
    return int(env(name))


receipt = {
    "schema": "mudae-crop.blood-toolchain.v1",
    "blood_version": env("BLOOD_VERSION"),
    "blood_commit": env("BLOOD_COMMIT"),
    "seed_tag": env("BLOOD_SEED_TAG"),
    "seed_sha256": env("BLOOD_SEED_SHA256_LINUX_X86_64"),
    "target": "x86_64-unknown-linux-gnu",
    "clang_version": env("CLANG_VERSION"),
    "stages": {
        "b1_bytes": env_int("STAGE_B1_BYTES"),
        "b1_sha256": env("STAGE_B1_SHA256"),
        "b2_bytes": env_int("STAGE_B2_BYTES"),
        "b2_sha256": env("STAGE_B2_SHA256"),
        "b3_bytes": env_int("STAGE_B3_BYTES"),
        "b3_sha256": env("STAGE_B3_SHA256"),
        "stage3_skipped": env("STAGE3_SKIPPED") == "true",
        "fixed_point": env("FIXED_POINT"),
        "stage_seconds": {
            "stage1": env_int("STAGE1_SECONDS"),
            "stage2": env_int("STAGE2_SECONDS"),
            "stage3": env_int("STAGE3_SECONDS"),
        },
    },
    "blood_exe_bytes": env_int("BLOOD_BYTES"),
    "blood_exe_sha256": env("BLOOD_SHA256"),
    "std_store_files": env_int("STD_STORE_FILES"),
    "std_store_bytes": env_int("STD_STORE_BYTES"),
    "smoke": {
        "program": "blood new hello",
        "version": env("SMOKE_VERSION"),
        "test_json": env("SMOKE_TEST_JSON"),
        "hello_exe_sha256": env("SMOKE_HELLO_SHA256"),
        "hello_exe_output": env("SMOKE_HELLO_OUTPUT"),
        "hello_exe_exit": 0,
    },
}
with open(sys.argv[1], "w", encoding="utf-8", newline="\n") as handle:
    json.dump(receipt, handle, indent=2, ensure_ascii=False)
    handle.write("\n")
PY

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "## Blood toolchain — compilador Linux"
        echo ""
        echo "- Versão: \`$BLOOD_VERSION\`"
        echo "- Commit Blood: \`$BLOOD_COMMIT\`"
        echo "- Target: \`x86_64-unknown-linux-gnu\`"
        echo "- Seed bootstrap: \`$BLOOD_SEED_TAG\` (SHA-256 \`$BLOOD_SEED_SHA256_LINUX_X86_64\`)"
        echo "- \`blood\`: $blood_bytes bytes, SHA-256 \`$blood_hash\`"
        echo "- Fixed point: $fixed_point"
        echo "- \`std-store\`: $std_store_files arquivos, $std_store_bytes bytes"
        echo "- Smoke \`blood new hello\`: teste ok, \`hello\` -> $hello_output"
        echo ""
    } >> "$GITHUB_STEP_SUMMARY"
fi

echo "blood-linux: OK version=$BLOOD_VERSION commit=$BLOOD_COMMIT blood=${blood_bytes}B sha256=$blood_hash fixed_point=$fixed_point"
echo "blood-linux: artifact=$out_dir"
