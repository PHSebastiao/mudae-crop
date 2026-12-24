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
# Banda de confirmação (issue #75): `median_ns` pura entre 10% e 20% não
# reprova de uma vez — o runner compartilhado oscila ~11% em código idêntico
# (incidente do preview, re-run passou). Nesse caso o script mede PARES
# novos (baseline da revisão anterior e atual, lado a lado no tempo) até
# BENCH_CONFIRM_ATTEMPTS pares no total (padrão 3) e reprova só se a
# mediana das razões entre pares passar de 10%. Falha dura dispensa
# confirmação: `insts` > 10% (determinístico) e `median_ns` > 20% reprovam
# no primeiro par. A regra e a matemática vivem em ci/bench-gate.py.
#
# Sem revisão anterior com o esqueleto (primeiro commit da branch), gera o
# baseline inicial e avisa; o compare passa a ser exigido nos próximos pushes.
#
# Blood 0.0.21 (issue #74): `blood bench` sem alvo posicional não roda bench
# nenhum e sai com código 1 ("8 other matching benchmarks were not run") —
# no 0.0.19 o bench pelado media o workspace inteiro. Por isso os alvos do
# harness são derivados de packages/*/bench.blood (assinatura exata, sem
# `needs`) e passados como NAMEs posicionais nas três invocações.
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
rm -f -- "$tmp"/mudae_crop-bench-baseline-*.jsonl "$tmp"/mudae_crop-bench-current-*.jsonl

# Pares totais na confirmação da banda marginal (#75); só entra em cena
# quando o primeiro par acusa median_ns entre 10% e 20% (ver bench-gate.py).
confirm_attempts=${BENCH_CONFIRM_ATTEMPTS:-3}
case $confirm_attempts in
    ''|*[!0-9]*) confirm_attempts=3 ;;
esac
if [ "$confirm_attempts" -lt 1 ]; then
    confirm_attempts=1
fi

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

# Alvos do harness do `blood bench` na árvore $1: namespace + nome de cada
# `pub fn bench_*(mut b: std.perf.Bencher) -> u64` sem `needs` (os com
# `needs { Tasks }` são medidos pelo driver packages/bench_tasks, #73).
# Lista vazia => invocação pelada (comportamento anterior ao Blood 0.0.21).
bench_targets_for() {
    local dir=$1 f ns line name
    for f in "$dir"/packages/*/bench.blood; do
        [ -f "$f" ] || continue
        ns=$(sed -n 's/^namespace //p' "$f" | head -n 1)
        [ -n "$ns" ] || continue
        while IFS= read -r line; do
            name=$(printf '%s' "$line" | sed -n 's/.*fn \(bench_[A-Za-z0-9_]*\).*/\1/p')
            [ -n "$name" ] && printf '%s.%s\n' "$ns" "$name"
        done < <(grep -E '^pub fn bench_[A-Za-z0-9_]*\(mut b: std\.perf\.Bencher\) -> u64 \{' "$f" | grep -v 'needs' || true)
    done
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

# Mede UM par da comparação (issue #75): baseline da revisão anterior em
# $prev_dir e atual na raiz, com as linhas paralelas fundidas dos dois
# lados. O código de saída do `blood bench --compare` interno vai para a
# variável global compare_rc (0 = passou) em vez de derrubar o script: quem
# decide o veredito é o ci/bench-gate.py sobre os pares, e o rc interno só
# volta a reprovar sozinho quando persiste (ver o laço principal).
# Retorna 1 se o lado baseline não compila/roda — no primeiro par isso cai
# no fallback de baseline inicial; nos de confirmação, o laço julga com os
# pares já medidos.
compare_rc=0
measure_pair() {
    local base_i=$1 cur_i=$2
    if ! (
        cd "$prev_dir"
        if [ -f package.lock ]; then
            "$blood_bin" pkg fetch
        fi
        targets=$(bench_targets_for "$prev_dir")
        # shellcheck disable=SC2086
        "$blood_bin" bench $targets --samples "$samples" --hw --save "$base_i"
    ); then
        return 1
    fi
    compare_rc=0
    targets=$(bench_targets_for "$root")
    # shellcheck disable=SC2086
    "$blood_bin" bench $targets --samples "$samples" --compare "$base_i" --save "$cur_i" || compare_rc=$?
    parallel_rows "$prev_dir" "$baseline_parallel"
    merge_parallel_rows "$base_i" "$baseline_parallel"
    parallel_rows "$root" "$current_parallel" strict
    merge_parallel_rows "$cur_i" "$current_parallel"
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

    # Laço de pares (#75): o primeiro par é a triagem de sempre. Só a banda
    # marginal de median_ns (gate sai 3) pede pares novos, até
    # confirm_attempts no total; o veredito final é a mediana das razões
    # entre pares (ci/bench-gate.py --final). As linhas paralelas do driver
    # próprio (#73) são fundidas dentro de measure_pair, depois do
    # --compare interno, para ele não estranhar rows que o harness nunca
    # emite; o gate julga as duas fontes.
    pair_files=()
    compare_failures=0
    attempt=1
    while :; do
        if [ "$attempt" -eq 1 ]; then
            base_i=$baseline
            cur_i=$current
        else
            base_i="$tmp/mudae_crop-bench-baseline-$attempt.jsonl"
            cur_i="$tmp/mudae_crop-bench-current-$attempt.jsonl"
            echo "bench-compare: par de confirmação $attempt/$confirm_attempts (banda marginal de median_ns)"
        fi
        if ! measure_pair "$base_i" "$cur_i"; then
            if [ "$attempt" -eq 1 ]; then
                # Revisão anterior existe mas não compila (ex.: um push que o CI reprovou
                # e foi corrigido no commit seguinte). Não dá para bench dela; gera a
                # baseline inicial da revisão atual e exige o compare no próximo push.
                echo "::notice title=blood bench::Baseline da revisão anterior $base não compila; gerando baseline inicial da revisão atual. O --compare passa a ser exigido no próximo push."
                rm -f -- "$baseline"
                if [ -f package.lock ]; then
                    "$blood_bin" pkg fetch
                fi
                targets=$(bench_targets_for "$root")
                # shellcheck disable=SC2086
                "$blood_bin" bench $targets --samples "$samples" --hw --save "$current"
                exit 0
            fi
            echo "::warning title=blood bench::par de confirmação $attempt não mediu; julgando com os ${#pair_files[@]} arquivos já medidos"
            break
        fi
        pair_files+=("$base_i" "$cur_i")
        if [ "$compare_rc" -ne 0 ]; then
            compare_failures=$((compare_failures + 1))
        fi

        if [ "${#pair_files[@]}" -eq 2 ]; then
            # Triagem do primeiro par: 0 passa, 1 é falha dura (insts ou
            # median_ns > 20%), 3 é a banda marginal que pede confirmação.
            gate_rc=0
            python3 "$root/ci/bench-gate.py" "${pair_files[@]}" || gate_rc=$?
            if [ "$gate_rc" -eq 1 ]; then
                exit 1
            fi
            if [ "$gate_rc" -ne 0 ] && [ "$gate_rc" -ne 3 ]; then
                echo "::error title=blood bench::ci/bench-gate.py falhou na triagem (rc=$gate_rc)"
                exit "$gate_rc"
            fi
            if [ "$gate_rc" -eq 0 ]; then
                if [ "$compare_rc" -ne 0 ]; then
                    # O --compare interno reprovou algo que o gate de
                    # insts/median_ns não vê (alocações/cópias/RSS): vale
                    # o veredito dele, como antes desta mudança.
                    echo "::error title=blood bench::blood bench --compare reprovou a revisão atual (rc=$compare_rc) sem regressão de insts/median_ns no gate"
                    exit 1
                fi
                exit 0
            fi
            if [ "$confirm_attempts" -le 1 ]; then
                break
            fi
        elif [ "${#pair_files[@]}" -ge $((confirm_attempts * 2)) ]; then
            break
        fi
        attempt=$((attempt + 1))
    done

    # Adjudicação final sobre todos os pares medidos (issue #75).
    gate_rc=0
    python3 "$root/ci/bench-gate.py" --final "${pair_files[@]}" || gate_rc=$?
    pair_count=$(( ${#pair_files[@]} / 2 ))
    if [ "$gate_rc" -eq 0 ] && [ "$pair_count" -ge 2 ] && [ "$compare_failures" -ge "$pair_count" ]; then
        # O --compare interno reprovou em TODOS os pares (algo determinístico
        # que o gate não julga, persistente entre execuções): reprova junto.
        echo "::error title=blood bench::blood bench --compare reprovou em todos os $pair_count pares"
        exit 1
    fi
    exit "$gate_rc"
else
    echo "::notice title=blood bench::Revisão anterior (${base:-ausente}) sem o esqueleto Blood; gerando baseline inicial. O --compare passa a ser exigido no próximo push."
    targets=$(bench_targets_for "$root")
    # shellcheck disable=SC2086
    "$blood_bin" bench $targets --samples "$samples" --hw --save "$current"
    parallel_rows "$root" "$current_parallel" strict
    merge_parallel_rows "$current" "$current_parallel"
    exit 0
fi

# O portão de insts/median_ns (com a banda de confirmação da issue #75)
# vive em ci/bench-gate.py, chamado pelo laço de pares acima.
