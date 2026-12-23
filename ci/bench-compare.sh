#!/usr/bin/env bash
# bench-compare.sh [BASE_REV]
#
# Gancho do `blood bench --compare` (issue #29, spec §15). Gera o baseline da
# revisão anterior no mesmo runner e compara a revisão atual contra ele:
# `blood bench --compare` retorna 2 quando há regressão além do portão do Blood
# (instruções/alocações/cópias determinísticas acima do limite, ou parede/RSS
# confirmados acima de 10–12%); qualquer saída diferente de zero falha o job.
#
# Sem revisão anterior com o esqueleto (primeiro commit da branch), gera o
# baseline inicial e avisa; o compare passa a ser exigido nos próximos pushes.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"

blood_bin=${BLOOD:-blood}
if [ "${1:-}" != "" ]; then
    base=$1
elif [ "${GITHUB_EVENT_BEFORE:-}" != "" ]; then
    base=$GITHUB_EVENT_BEFORE
elif git rev-parse --verify --quiet 'HEAD^' >/dev/null 2>&1; then
    base=$(git rev-parse 'HEAD^')
else
    base=""
fi

samples=${BENCH_SAMPLES:-5}
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
baseline="$tmp/brejelinha-bench-baseline.jsonl"
current="$tmp/brejelinha-bench-current.jsonl"
prev_dir="$tmp/brejelinha-bench-prev"
rm -f -- "$baseline" "$current"

cleanup() {
    if [ -d "$prev_dir" ]; then
        git worktree remove --force "$prev_dir" >/dev/null 2>&1 || rm -rf -- "$prev_dir"
    fi
}
trap cleanup EXIT

has_previous_skeleton() {
    [ -n "$base" ] || return 1
    [ "$base" != "0000000000000000000000000000000000000000" ] || return 1
    git rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1 || return 1
    git cat-file -e "$base:workspace.blood" 2>/dev/null || return 1
    git cat-file -e "$base:packages/core/bench.blood" 2>/dev/null || return 1
}

if has_previous_skeleton; then
    rm -rf -- "$prev_dir"
    git worktree add --detach --quiet "$prev_dir" "$base"
    echo "bench-compare: baseline da revisão anterior $base"
    (
        cd "$prev_dir"
        "$blood_bin" bench --samples "$samples" --hw --save "$baseline"
    )
    echo "bench-compare: comparando a revisão atual contra $base (blood bench --compare)"
    "$blood_bin" bench --samples "$samples" --compare "$baseline" --save "$current"
else
    echo "::notice title=blood bench::Revisão anterior (${base:-ausente}) sem o esqueleto Blood; gerando baseline inicial. O --compare passa a ser exigido no próximo push."
    "$blood_bin" bench --samples "$samples" --hw --save "$current"
fi
