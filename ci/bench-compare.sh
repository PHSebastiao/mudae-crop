#!/usr/bin/env bash
# bench-compare.sh [BASE_REV]
#
# Gancho do `blood bench --compare` (issue #29, spec §15). Gera o baseline da
# revisão anterior no mesmo runner e compara a revisão atual contra ele:
#   - `blood bench --compare` retorna 2 quando há regressão além do portão do
#     Blood (instruções/alocações/cópias determinísticas acima do limite, ou
#     parede/RSS confirmados acima de 10–12%);
#   - se o runner não oferecer contadores de hardware (insts nulo no baseline),
#     o próprio `--compare` não julga parede; por isso o script compara também
#     median_ns das duas execuções e falha se piorar mais de 10%.
#
# Sem revisão anterior com o esqueleto (primeiro commit da branch), gera o
# baseline inicial e avisa; o compare passa a ser exigido nos próximos pushes.
set -euo pipefail

root=$(git rev-parse --show-toplevel)
cd "$root"

blood_bin=${BLOOD:-blood}
if [ -f package.lock ]; then
    "$blood_bin" pkg fetch
fi
if [ "${1:-}" != "" ]; then
    base=$1
elif [ "${GITHUB_EVENT_BEFORE:-}" != "" ]; then
    base=$GITHUB_EVENT_BEFORE
else
    base=""
fi
if [ -z "$base" ] || [ "$base" = "0000000000000000000000000000000000000000" ]; then
    if git rev-parse --verify --quiet 'HEAD^' >/dev/null 2>&1; then
        base=$(git rev-parse 'HEAD^')
    else
        base=""
    fi
fi

samples=${BENCH_SAMPLES:-5}
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
baseline="$tmp/mudae_crop-bench-baseline.jsonl"
current="$tmp/mudae_crop-bench-current.jsonl"
prev_dir="$tmp/mudae_crop-bench-prev"
rm -f -- "$baseline" "$current"

cleanup() {
    if [ -d "$prev_dir" ]; then
        git worktree remove --force "$prev_dir" >/dev/null 2>&1 || rm -rf -- "$prev_dir"
    fi
}
trap cleanup EXIT

has_previous_skeleton() {
    [ -n "$base" ] || return 1
    git rev-parse --verify --quiet "$base^{commit}" >/dev/null 2>&1 || return 1
    git cat-file -e "$base:workspace.blood" 2>/dev/null || return 1
    git cat-file -e "$base:packages/core/bench.blood" 2>/dev/null || return 1
}

if has_previous_skeleton; then
    rm -rf -- "$prev_dir"
    git worktree add --detach --quiet "$prev_dir" "$base"
    echo "bench-compare: baseline da revisão anterior $base"
    if (
        cd "$prev_dir"
        if [ -f package.lock ]; then
            "$blood_bin" pkg fetch
        fi
        "$blood_bin" bench --samples "$samples" --hw --save "$baseline"
    ); then
        echo "bench-compare: comparando a revisão atual contra $base (blood bench --compare)"
        "$blood_bin" bench --samples "$samples" --compare "$baseline" --save "$current"
    else
        # Revisão anterior existe mas não compila (ex.: um push que o CI reprovou
        # e foi corrigido no commit seguinte). Não dá para bench dela; gera a
        # baseline inicial da revisão atual e exige o compare no próximo push.
        echo "::notice title=blood bench::Baseline da revisão anterior $base não compila; gerando baseline inicial da revisão atual. O --compare passa a ser exigido no próximo push."
        rm -f -- "$baseline"
        if [ -f package.lock ]; then
            "$blood_bin" pkg fetch
        fi
        "$blood_bin" bench --samples "$samples" --hw --save "$current"
        exit 0
    fi
else
    echo "::notice title=blood bench::Revisão anterior (${base:-ausente}) sem o esqueleto Blood; gerando baseline inicial. O --compare passa a ser exigido no próximo push."
    "$blood_bin" bench --samples "$samples" --hw --save "$current"
    exit 0
fi

# Sem PMU o `--compare` do Blood 0.0.19 não julga tempo de parede (exige insts
# planos); este portão garante o limite de 10% de piora em median_ns.
python3 - "$baseline" "$current" <<'PY'
import json
import sys


def last_jsonl(path):
    last = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.strip():
                last = line
    if last is None:
        raise SystemExit(f"bench-compare: {path} vazio")
    return json.loads(last)


base = last_jsonl(sys.argv[1])
cur = last_jsonl(sys.argv[2])
base_rows = {row["name"]: row for row in base.get("rows", [])}
cur_rows = {row["name"]: row for row in cur.get("rows", [])}

# Piso de ruído: medianas de nanobenchmarks (dezenas de ns) variam ±50% com o
# runner compartilhado; abaixo de 100 µs o sinal não é confiável para julgar
# regressão de 10%.
NOISE_FLOOR_NS = 100_000

checked = 0
failed = []
for name, old in base_rows.items():
    new = cur_rows.get(name)
    if new is None:
        continue
    old_insts = old.get("insts")
    new_insts = new.get("insts")
    if old_insts and new_insts and old_insts > 0 and new_insts > 0:
        metric = "insts"
        ratio = new_insts / old_insts
    else:
        old_ns = old.get("median_ns")
        new_ns = new.get("median_ns")
        if not old_ns or not new_ns or old_ns <= 0 or new_ns <= 0:
            continue
        metric = "median_ns"
        ratio = new_ns / old_ns
        if old_ns < NOISE_FLOOR_NS:
            print(f"bench-compare: {name}: mediana {old_ns} ns abaixo do piso de ruído ({NOISE_FLOOR_NS} ns) — comparação ignorada")
            continue
    checked += 1
    pct = (ratio - 1.0) * 100.0
    print(f"bench-compare: {name}: {metric} {pct:+.2f}% (limite de piora: 10%)")
    if ratio > 1.10:
        failed.append((name, metric, pct))

if checked == 0:
    print("bench-compare: nenhum benchmark comum entre as revisões")
if failed:
    for name, metric, pct in failed:
        print(f"::error title=blood bench regression::{name}: {metric} piorou {pct:+.2f}% (>10%)")
    sys.exit(1)
PY
