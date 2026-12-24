#!/usr/bin/env python3
"""Portão de parede/instruções do bench-compare (issue #75, spec §15).

Uso:
    python3 ci/bench-gate.py [--final] BASE CURRENT [BASE CURRENT ...]

Sem `--final` (triagem, um par): sai 1 em falha dura, 3 quando a única
suspita é `median_ns` na banda marginal (10%, 20%], 0 quando passa.
Com `--final` (N pares): julga a **mediana das razões** entre pares —
`insts` > 10% ou `median_ns` > 10% falha; nunca sai 3 (a banda marginal
já foi confirmada com pares repetidos pelo chamador).

Por que a banda marginal existe (issue #75): no runner compartilhado do
CI, código idêntico oscilou +11,54% em `bench_render_preview_half_mp`
(run 51531741625; o re-run da mesma revisão passou). O p95 dentro de uma
execução não captura isso — nos logs do incidente ele ficou a 1–2% da
mediana, ou seja, a variância é entre execuções (carga/turbo do host),
não entre amostras. Repetir o **par** (baseline e atual, lado a lado no
tempo) e julgar a mediana das razões cancela a oscilação dos dois lados;
uma regressão real persiste nos três pares e continua reprovando.
Acima de 20% não há banda que confirme: é falha imediata. `insts` (contador
determinístico) também falha direto — não tem ruído de parede.
"""

import json
import os
import statistics
import sys

# Piso de ruído: medianas de nanobenchmarks (dezenas de ns) variam ±50% com o
# runner compartilhado; abaixo de 100 µs o sinal não é confiável para julgar
# regressão de 10%.
NOISE_FLOOR_NS = 100_000
LIMIT = 1.10
MARGINAL_MAX = 1.20  # acima disto, median_ns falha sem confirmar


def last_jsonl(path):
    last = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.strip():
                last = line
    if last is None:
        raise SystemExit(f"bench-compare: {path} vazio")
    return json.loads(last)


def main(argv):
    final = "--final" in argv
    paths = [a for a in argv if a != "--final"]
    if len(paths) < 2 or len(paths) % 2:
        raise SystemExit("bench-gate: esperado um ou mais pares BASE CURRENT")

    pairs = []
    for i in range(0, len(paths), 2):
        base = last_jsonl(paths[i])
        cur = last_jsonl(paths[i + 1])
        pairs.append((
            {row["name"]: row for row in base.get("rows", [])},
            {row["name"]: row for row in cur.get("rows", [])},
        ))

    # name -> {"insts": [razões], "median_ns": [razões]}
    ratios = {}
    names = []
    for base_rows, cur_rows in pairs:
        for name, old in base_rows.items():
            new = cur_rows.get(name)
            if new is None:
                continue
            if name not in ratios:
                ratios[name] = {"insts": [], "median_ns": []}
                names.append(name)
            old_insts, new_insts = old.get("insts"), new.get("insts")
            if old_insts and new_insts and old_insts > 0 and new_insts > 0:
                ratios[name]["insts"].append(new_insts / old_insts)
                continue
            old_ns, new_ns = old.get("median_ns"), new.get("median_ns")
            if not old_ns or not new_ns or old_ns <= 0 or new_ns <= 0:
                continue
            if old_ns < NOISE_FLOOR_NS:
                continue
            ratios[name]["median_ns"].append(new_ns / old_ns)

    checked = 0
    failed = []    # (name, metric, pct) — falha dura ou mediana final > limite
    marginal = []  # (name, pct) — só na triagem com um par
    for name in names:
        for metric in ("insts", "median_ns"):
            vals = ratios[name][metric]
            if not vals:
                continue
            # A precedência insts > median_ns é por par (na coleta acima):
            # par com contador não gera razão de parede, então os dois
            # listas nunca medem o mesmo par duas vezes.
            checked += 1
            if final or len(vals) > 1:
                ratio = statistics.median(vals)
                detail = ", ".join(f"{(v - 1) * 100:+.2f}%" for v in vals)
                print(f"bench-compare: {name}: {metric} mediana {ratio:.4f} "
                      f"({(ratio - 1) * 100:+.2f}%; pares: {detail}; limite de piora: 10%)")
                if ratio > LIMIT:
                    failed.append((name, metric, (ratio - 1) * 100))
            else:
                ratio = vals[0]
                pct = (ratio - 1) * 100
                suffix = ""
                if metric == "median_ns" and len(pairs) == 1:
                    old = pairs[0][0].get(name, {})
                    new = pairs[0][1].get(name, {})
                    if old.get("p95_ns") and new.get("p95_ns"):
                        suffix = (f" [p95 {(new['p95_ns'] / old['p95_ns'] - 1) * 100:+.2f}%"
                                  f" — só diagnóstico; a banda não absolve a mediana]")
                print(f"bench-compare: {name}: {metric} {pct:+.2f}% (limite de piora: 10%){suffix}")
                if metric == "insts":
                    if ratio > LIMIT:
                        failed.append((name, metric, pct))
                elif ratio > MARGINAL_MAX:
                    failed.append((name, metric, pct))
                elif ratio > LIMIT:
                    marginal.append((name, pct))

    # Aviso de piso de ruído (só o primeiro par, como antes): alguma row
    # comum abaixo do piso foi ignorada em vez de julgada.
    if len(pairs) == 1:
        base_rows, cur_rows = pairs[0]
        for name, old in base_rows.items():
            new = cur_rows.get(name)
            if new is None:
                continue
            if old.get("insts") and new.get("insts"):
                continue
            old_ns = old.get("median_ns") or 0
            if 0 < old_ns < NOISE_FLOOR_NS:
                print(f"bench-compare: {name}: mediana {old_ns} ns abaixo do piso de "
                      f"ruído ({NOISE_FLOOR_NS} ns) — comparação ignorada")

    # Meta formal da spec §15 (issue #73): GIF 100 quadros 450×700 sem alvo em
    # ≤ 1,0 s com 8 threads. Nos runners com menos de 8 núcleos o absoluto não
    # é exigível (o portão acima é a regressão relativa); a linha só deixa a
    # meta visível em todo run do CI.
    META_GIF_NS = 1_000_000_000
    gif_row = pairs[-1][1].get("mudae_crop.gif.bench_gif_encode_100f_450x700_parallel")
    if gif_row and gif_row.get("median_ns"):
        print(
            f"bench-compare: meta §15 GIF sem alvo ≤ {META_GIF_NS} ns com 8 threads; "
            f"atual {gif_row['median_ns']} ns (BLOOD_THREADS={os.environ.get('BLOOD_THREADS', '?')})"
        )

    if checked == 0:
        print("bench-compare: nenhum benchmark comum entre as revisões")
    if failed:
        for name, metric, pct in failed:
            print(f"::error title=blood bench regression::{name}: {metric} piorou {pct:+.2f}% (>10%)")
        return 1
    if marginal and not final:
        for name, pct in marginal:
            print(f"::warning title=blood bench::{name}: median_ns {pct:+.2f}% na banda marginal "
                  f"(10%, 20%] — confirmando com pares repetidos antes de acusar")
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
