#!/usr/bin/env bash
# bench-compare.sh [BASE_REV]
#
# Gancho do `blood bench --compare` (issue #29, spec §15). Gera o baseline da
# revisão anterior no mesmo runner e compara a revisão atual contra ele.
# As funções `bench_*` com `needs { Tasks }` são invisíveis ao harness
# (issue #73): quem as mede é o driver próprio de `packages/bench_tasks`,
# cujas linhas JSON são fundidas no mesmo envelope `rows` dos dois lados
# antes do portão de tempo de parede abaixo — o `--compare` interno do
# Blood continua julgando só as rows do harness:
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

# Largura do PoolTasks dos benches paralelos (issue #73): as metas formais
# da spec §15 são "com 8 threads" (GIF 100 quadros 450×700 sem alvo
# ≤ 1,0 s; com alvo ≤ 4 s), então o CI pede 8 workers nos dois lados da
# comparação. Em runner com menos núcleos físicos o valor é teto nominal —
# o portão é a regressão relativa (>10%), não o absoluto; ver bench/README.
export BLOOD_THREADS=${BENCH_THREADS:-8}

samples=${BENCH_SAMPLES:-5}
export BENCH_SAMPLES="$samples"
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
baseline="$tmp/mudae_crop-bench-baseline.jsonl"
current="$tmp/mudae_crop-bench-current.jsonl"
baseline_parallel="$tmp/mudae_crop-bench-baseline-parallel.txt"
current_parallel="$tmp/mudae_crop-bench-current-parallel.txt"
driver_bin="$tmp/mudae_crop-bench-tasks"
prev_dir="$tmp/mudae_crop-bench-prev"
rm -f -- "$baseline" "$current" "$baseline_parallel" "$current_parallel"

cleanup() {
    if [ -d "$prev_dir" ]; then
        git worktree remove --force "$prev_dir" >/dev/null 2>&1 || rm -rf -- "$prev_dir"
    fi
}
trap cleanup EXIT

# Driver dos benches paralelos (issue #73): compila `packages/bench_tasks`
# na raiz dada e grava as linhas `__BLOOD_BENCH_JSON__` em $2. Revisão
# anterior sem o pacote (anterior à #73) fica sem linhas paralelas — o
# portão abaixo só julga nomes comuns, então a primeira revisão com o
# driver entra sem comparação e passa a ser guardada nas seguintes.
# `strict` (revisão atual) transforma falha em erro do job.
parallel_rows() {
    local dir=$1 out=$2 strict=${3:-}
    rm -f -- "$out" "$driver_bin"
    : > "$out"
    if [ ! -f "$dir/packages/bench_tasks/main.blood" ]; then
        echo "bench-compare: revisão em $dir sem packages/bench_tasks; sem linhas paralelas do lado dela"
        return 0
    fi
    if ! (cd "$dir" && "$blood_bin" build bench_tasks.main -o "$driver_bin"); then
        if [ -n "$strict" ]; then
            echo "::error title=blood bench::falha ao compilar o driver paralelo (packages/bench_tasks)" >&2
            exit 1
        fi
        echo "::warning title=blood bench::driver paralelo não compila na revisão anterior; seguindo só com as rows do harness" >&2
        return 0
    fi
    if ! "$driver_bin" > "$out"; then
        if [ -n "$strict" ]; then
            echo "::error title=blood bench::driver paralelo (packages/bench_tasks) falhou" >&2
            exit 1
        fi
        echo "::warning title=blood bench::driver paralelo falhou na revisão anterior; seguindo só com as rows do harness" >&2
        : > "$out"
    fi
}

# Funde as linhas do driver paralelo no envelope JSONL de $1 (última
# linha), traduzindo `BenchReport` para o formato de row do `--save`
# (`name/ck/ips/batch_ns/median_ns/p95_ns/insts/...`). Sem hardware
# counters do nosso lado: `insts` nulo faz o portão abaixo julgar por
# `median_ns`, com o piso de ruído de 100 µs de sempre.
merge_parallel_rows() {
    python3 - "$1" "$2" <<'PY'
import json
import sys

envelope_path, driver_path = sys.argv[1], sys.argv[2]
prefix = "__BLOOD_BENCH_JSON__"
rows = []
try:
    with open(driver_path, encoding="utf-8") as f:
        lines = f.read().splitlines()
except FileNotFoundError:
    lines = []
for line in lines:
    if not line.startswith(prefix):
        continue
    rep = json.loads(line[len(prefix):])
    stats = rep["stats"]
    rows.append({
        "name": rep["name"],
        "ck": rep.get("checksum", 0),
        "ips": stats["iters_per_sample"],
        "batch_ns": rep.get("batch_ns", []),
        "median_ns": stats["median_ns_per_iter"],
        "p95_ns": stats["p95_ns_per_iter"],
        "insts": None,
        "cycles": None,
        "allocs": stats.get("allocs_per_iter", 0.0),
        "heap_bytes": stats.get("heap_bytes_per_iter", 0.0),
        "buffer_copies": stats.get("buffer_copies_per_iter", 0.0),
        "peak_rss_bytes": rep.get("peak_rss_bytes"),
        "twin_ratio": None,
    })
if not rows:
    sys.exit(0)
with open(envelope_path, encoding="utf-8") as f:
    kept = [line for line in f.read().splitlines() if line.strip()]
if not kept:
    sys.exit(0)
env = json.loads(kept[-1])
by_name = {row["name"]: row for row in env.get("rows", [])}
by_name.update({row["name"]: row for row in rows})
env["rows"] = list(by_name.values())
with open(envelope_path, "w", encoding="utf-8") as f:
    f.write(json.dumps(env) + "\n")
PY
}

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
        # Linhas paralelas do driver próprio (#73), fundidas depois do
        # --compare interno para ele não estranhar rows que o harness
        # nunca emite; o portão Python abaixo julga as duas fontes.
        parallel_rows "$prev_dir" "$baseline_parallel"
        merge_parallel_rows "$baseline" "$baseline_parallel"
        parallel_rows "$root" "$current_parallel" strict
        merge_parallel_rows "$current" "$current_parallel"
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
    parallel_rows "$root" "$current_parallel" strict
    merge_parallel_rows "$current" "$current_parallel"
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

# Meta formal da spec §15 (issue #73): GIF 100 quadros 450×700 sem alvo em
# ≤ 1,0 s com 8 threads. Nos runners com menos de 8 núcleos o absoluto não
# é exigível (o portão acima é a regressão relativa); a linha abaixo só
# deixa a meta visível em todo run do CI.
META_GIF_NS = 1_000_000_000
gif_row = cur_rows.get("mudae_crop.gif.bench_gif_encode_100f_450x700_parallel")
if gif_row and gif_row.get("median_ns"):
    print(
        f"bench-compare: meta §15 GIF sem alvo ≤ {META_GIF_NS} ns com 8 threads; "
        f"atual {gif_row['median_ns']} ns (BLOOD_THREADS={__import__('os').environ.get('BLOOD_THREADS', '?')})"
    )

if checked == 0:
    print("bench-compare: nenhum benchmark comum entre as revisões")
if failed:
    for name, metric, pct in failed:
        print(f"::error title=blood bench regression::{name}: {metric} piorou {pct:+.2f}% (>10%)")
    sys.exit(1)
PY
