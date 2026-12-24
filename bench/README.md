# Régua do projeto: máquina, corpus e medidas do original

Esta pasta guarda a referência da issue #34: a máquina ([MACHINE.md](MACHINE.md)), o
corpus gerado ([corpus/README.md](corpus/README.md)), os scripts de geração e de
medição, e os números do **original** (`master`, v0.4.1, commit `8717dc7`).

Tudo o que foi medido sem GUI está em `results-original.json`; o que só existe com a
janela aberta (Tauri/WebView2) está listado como **pendente, manual** mais abaixo.

## Como rodar

```powershell
node bench/generate-corpus.mjs                         # recria o corpus em bench/corpus/
NODE_OPTIONS=--expose-gc npx vite-node bench/bench.ts  # mede e reescreve results-original.json
NODE_OPTIONS=--expose-gc npx vite-node bench/memory-probe.ts  # sonda de memória isolada
```

`bench/bench.ts` usa o `@napi-rs/canvas` (Skia) no lugar do canvas do WebView2 e roda o
próprio `src/core` do original; o `bench.ts` gera o bundle do worker de GIF em pasta
temporária, sobe `min(4, núcleos − 1)` workers (o mesmo `gifEncoderPoolSize` do app) e
compara byte a byte com a codificação em thread principal. Medidas de tempo são
medianas de 3–12 rodadas após aquecimento, salvo indicação; detalhes de cada rodada
estão no JSON.

## Benches paralelos e o driver próprio (issue #73)

O `blood bench` do Blood preso (v0.0.19 @ `0154c82c`) **ignora** funções
`bench_*` que declaram `needs { ... }` na assinatura — é uma rejeição
explícita no runner (`bench_check_fn_sig`: _"benchmark function cannot
declare `needs`"_), e o driver que o harness gera só provê `Env`/`Stdio`.
Pelo lado de cá não há contorno dentro do harness: prover um layer
(`std.tasks.Tasks = std.tasks.PoolTasks`) fora de `main`/`test` exige que
a função declare o `needs` correspondente — as duas regras se fecham.
Foi assim que o caminho paralelo do GIF e o `render_frame` paralelo
ficaram sem bench na #51.

A solução é um driver nosso, `packages/bench_tasks` (molde do
`packages/g5_retest`): um `main` que provê `SystemEnv`/`SystemStdio` e o
`PoolTasks`, chama as funções `bench_*` paralelas com um
`std.perf.Bencher` comum e emite, por bench, a mesma linha
`__BLOOD_BENCH_JSON__<BenchReport>` que o harness emite. O
`ci/bench-compare.sh` compila esse driver dos dois lados (revisão atual
e anterior), funde as linhas no envelope `rows` (`name`/`median_ns`/
`ck`…) do `--save` e o portão de tempo de parede existente as julga como
as outras rows: regressão >10% em `median_ns` falha, com o piso de ruído
de 100 µs de sempre e com `insts` nulo (o driver não mede PMU; o
`--compare` interno do Blood continua julgando só as rows do harness).

Benches cobertos pelo driver:

| Bench | Fixture | Meta da spec §15 |
| --- | --- | --- |
| `mudae_crop.gif.bench_gif_encode_100f_450x700_parallel` | 100 quadros 450×700, sem alvo | **≤ 1,0 s com 8 threads** |
| `mudae_crop.gif.bench_gif_optimize_target_parallel` | 20 quadros 128×96, alvo 20.000 B (a formal de 4 s é 100 quadros 450×700; a escada inteira custaria segundos por iteração só nesse bench) | ≤ 4 s na formal; aqui vale o relativo contra a serial |
| `mudae_crop.pixels.bench_render_final_card_450x700_parallel` | card 450×700 pelo `render_frame` | — |

A largura do pool é a do runtime do Blood: `BLOOD_THREADS` quando
definida, senão o número de núcleos da máquina. O CI fixa
`BLOOD_THREADS=8` nos dois lados da comparação (as metas são "com 8
threads") — em runner com menos núcleos físicos isso é teto nominal: o
portão é a **regressão relativa**, não o absoluto. O absoluto só é
exigível numa máquina com 8 threads de verdade; o script imprime a meta
de 1,0 s e o valor atual em todo run para ela ficar visível.

Para rodar à mão:

```bash
blood build bench_tasks.main -o /tmp/bench_tasks
BENCH_SAMPLES=5 BLOOD_THREADS=8 /tmp/bench_tasks        # os três
BENCH_SAMPLES=5 BLOOD_THREADS=8 /tmp/bench_tasks 0       # só o primeiro (0=gif, 1=optimize, 2=render)
```

Primeira medição no acer (i3-4005U, 2 núcleos/4 threads, com a máquina
sob a carga dos agentes paralelos da época — load ~7–9; `BENCH_SAMPLES=3`,
`BLOOD_THREADS=8`): GIF paralelo **3,49 s** de mediana (lotes 3,07–3,54 s)
contra 6,22 s da serial do harness na mesma janela; optimize paralelo
0,89 s (serial 2,25 s na primeira passada); render paralelo 49 ms
(serial 73–128 ms nas passadas, conforme a carga). Numa máquina de
2 núcleos físicos o absoluto de 1,0 s "com 8 threads" não é esperável —
o número honesto daqui é o relativo serial→paralelo e a prova de que
`BLOOD_THREADS=1` vs `8` muda o tempo (render: 274 ms → 73 ms na mesma
sessão). O absoluto da meta se mede em máquina com 8 threads.

O retorno de cada bench continua determinístico pela regra do projeto
(hash do resultado final via `black_box`, nunca acumulador por
iteração): os `ck` do caminho paralelo são os mesmos nos dois lados da
comparação e iguais aos do caminho serial no mesmo fixture.

## Portão de regressão e a banda de confirmação (issue #75)

A regra da spec §15 não mudou: piora >10% reprova. O que mudou é **como
`ci/bench-compare.sh` acusa** uma piora de `median_ns` (parede) sem
contadores — a métrica que ele julga quando o runner não oferece `insts`
(ou nas linhas do driver paralelo, que não medem PMU). A matemática vive
em `ci/bench-gate.py`, separada do shell para poder ser testada com
arquivos sintéticos (`python3 ci/bench-gate.py [--final] BASE CURRENT...`).

Três zonas por bench, sobre o par (baseline da revisão anterior, atual)
medido lado a lado no mesmo job:

| Zona | Métrica | Veredito |
| --- | --- | --- |
| Piso de ruído | `median_ns` da baseline < 100 µs | ignorada (de sempre: nanobenchmarks oscilam ±50%) |
| Dura | `insts` > +10%, ou `median_ns` > +20% | reprova no primeiro par, sem confirmar |
| Marginal | `median_ns` em (+10%, +20%] | **não acusa ainda**: mede pares novos até `BENCH_CONFIRM_ATTEMPTS` pares no total (padrão 3) e reprova só se a **mediana das razões entre pares** passar de +10% |

Por que pares repetidos, e não as outras opções do ticket:

- **O p95 dentro de uma execução não enxerga o problema.** No incidente do
  preview (abaixo), o p95 ficou a +1,41% da mediana na baseline
  (5.753.759 ns contra 5.673.730 ns) e a +0,49% na atual — banda de 1–2%,
  incapaz de absorver uma oscilação de 11,5% *entre* execuções. A variância
  do runner compartilhado (vizinho, turbo, carga do host) é entre processos,
  não entre amostras; quem a cancela é repetir o par no tempo, não alargar
  a banda dentro de um par.
- **Repetir só a atual não basta**: um baseline medido rápido demais
  (outlier para baixo) condena qualquer repetição da atual. O par novo
  remede os dois lados lado a lado; a mediana de 3 razões tolera um par
  ruim em qualquer direção.
- **Só avisar em `median_ns` pura abriria mão do portão** onde ele mais
  importa hoje (runner sem PMU e driver paralelo). A banda marginal mantém
  o sinal: regressão real persiste nos três pares e reprova (ver prova
  sintética no relatório da issue).
- **Tolerância por escala** (ms vs µs) foi preterida pelo piso de 100 µs já
  existente: abaixo dele o sinal é ruído declarado; acima, a confirmação
  por pares trata a oscilação sem afrouxar o limite de 10%.

Os dois incidentes que motivaram a mudança, ambos com código idêntico dos
dois lados: `bench_skeleton_loop` a +47,67% em dezenas de ns (run
51463932350 — resolvido com o piso de ruído) e
`bench_render_preview_half_mp` a +11,54% em milissegundos no merge da #55
(que não toca em `pixels`; o re-run da mesma revisão, run 51531741625,
passou com −6,0%: 5.335.510 ns contra 5.673.730 ns). O segundo é
exatamente a banda marginal: com a confirmação, ele se resolve dentro do
próprio job, sem re-run manual.

Custo: no caminho normal, **zero** — um par só, como antes. A banda
marginal é rara (oscilação de runner) e cada par extra custa uma rodada
completa de bench dos dois lados mais o driver paralelo; no log do run
51531741625 o passo inteiro levou ~2 min 37 s (baseline ~57 s, atual
~47 s, drivers ~40 s), então dois pares extras cabem folgadamente no
timeout de 25 min do job `bench`.

O `blood bench --compare` interno continua valendo, com uma costura:
o rc dele não derruba mais o script na hora (ele roda antes das linhas
paralelas existirem). Se o gate de `insts`/`median_ns` passa mas o
interno reprovou no primeiro par, reprova junto (alocações/cópias/RSS
seguem cobertos por ele, como antes); na adjudicação final, interna
reprovando **em todos os pares** também reprova — oscilação de parede
passa em pelo menos um par e se resolve pela mediana das razões.

## Verificação do CLI

`node bench/verify-corpus.mjs ./mudae_crop[.exe]` roda o CLI `mudae_crop render` sobre o
corpus e confere as dimensões do IHDR de cada PNG gerado (dimensões M1, modos M2, card/custom e
decoders JPEG/GIF). O caminho do corpus é resolvido a partir da raiz do repositório.

## Corpus

12 arquivos em `bench/corpus/` (~11 MB no total), todos desenhados por nós:

- 8 PNGs nas proporções 9:14, 14:9, 4:5, 3:4, 2:3, 1:1, 16:9 e 21:9 (450×700 até
  1920×1080), mais 1 PNG RGBA com transparência real (512×512);
- 1 JPEG de 12 MP (4000×3000, qualidade 85, com grão);
- 1 GIF animado de 150 quadros 450×700 a 40 ms (Carta 2×);
- 1 MP4 curto 450×700, 30 fps, 2 s (60 quadros), gerado pelo ffmpeg local.

O `manifest.json` guarda bytes, dimensões e SHA-256 de cada arquivo. Nada de arte de
personagem nem material de terceiros. O ffmpeg estava disponível; não houve pendência
de vídeo.

## Medidas do original (proxy Node, sem janela)

### Decodificação

| Arquivo                            | Decodificação (mediana) | Import completo* |
| ---------------------------------- | ----------------------: | ---------------: |
| `jpeg-12mp-4000x3000.jpg`          | **54,2 ms** (51,6–55,2) |          52,4 ms |
| `png-16x9-landscape-1920x1080.png` |                 11,0 ms |          11,3 ms |
| `png-9x14-portrait-450x700.png`    |                  2,1 ms |           2,3 ms |
| `png-3x4-portrait-900x1200.png`    |                  5,7 ms |           6,1 ms |
| `png-2x3-portrait-1000x1500.png`   |                  6,8 ms |           7,0 ms |
| `png-alpha-square-512x512.png`     |                  1,0 ms |           1,1 ms |

\* Import completo = leitura do arquivo + `detectFormat` + decodificação.

GIF do corpus (`gif-card-450x700-150f.gif`, 150 quadros, 6.388.160 B):
`decodeGif` do `src/core` levou **596,7 ms** (mediana; 588–611 ms) e o compositing dos
150 quadros em canvas como o `browser.ts` faz levou **722,3 ms** no total.

### Renderização e PNG

| Operação                                     |                Mediana |
| -------------------------------------------- | ---------------------: |
| `renderFrame` card PNG 450×700               |                2,49 ms |
| `renderFrame` JPEG 12 MP → 450×700           |                3,73 ms |
| `renderFrame` JPEG 12 MP → 567×882 (~0,5 MP) |            **4,58 ms** |
| `renderPng` PNG 450×700 → card 450×700       | **35,2 ms**, 142.291 B |
| `renderPng` JPEG 12 MP → 450×700             | **44,7 ms**, 350.302 B |

### GIF (Carta 2×, 450×700, sem Optimize)

| Caso                         |                 1 thread |     Pool de 4 workers do app |
| ---------------------------- | -----------------------: | ---------------------------: |
| 100 quadros                  | 3.167,1 ms / 3.497.409 B | **1.059,9 ms** / 3.497.409 B |
| 150 quadros (corpus inteiro) | 4.893,9 ms / 5.227.465 B | **1.658,6 ms** / 5.227.465 B |

O pool de 4 workers gerou exatamente os mesmos bytes da thread principal (comparação
byte a byte). Aquecimento com spawn dos 4 workers: 135,9 ms. O GIF de entrada do
corpus tem 6.388.160 B (NeuQuant do `@napi-rs/canvas`); o codificador do original
reescreveu os 150 quadros em 5.227.465 B.

### Memória

- GIF de 150 quadros 450×700 em RGBA cru: 150 × 450 × 700 × 4 = **189.000.000 B
  (180,24 MiB)**. Para 200 quadros: 240,33 MiB. O número da spec para 200 quadros
  1080×1080 confere: 200 × 1080 × 1080 × 4 = 933.120.000 B (~933 MB decimais / 890 MiB).
- Sonda isolada (processo novo, `--expose-gc`, Node + `@napi-rs/canvas`): base RSS
  160,6 MiB; após `decodeGif` dos 150 quadros **+220,7 MiB** (`arrayBuffers` 189,6 MiB);
  com os 150 canvases compostos **+408,0 MiB** de RSS. É o custo de manter todos os
  quadros decodificados, como o original faz.

## Pendente, manual (precisa da janela Tauri/WebView2 aberta)

- Abrir até o primeiro quadro (marcação no início e no primeiro `present`) — meta
  200 ms Windows / 300 ms Linux.
- Memória com prancheta vazia (contador do sistema) — meta 80 MB.
- Memória com 20 blocos e um GIF de 200 quadros — meta 600 MB (a sonda acima cobre só
  os quadros RGBA do GIF).
- CPU parado, sem reprodução (contador do `pkg/ui`) — meta 0 quadros desenhados.
- Ponteiro até a tela durante o gesto (registro de tempo por evento) — meta 1 quadro a
  60 Hz.
- Enviar textura 450×700 (Portão G3; no original é canvas do WebView2) — meta 2 ms.
- GIF com alvo de tamanho (Optimize): o `gifsicle-wasm-browser` exige Worker de
  navegador e não roda no Node — meta 4 s.
- Tamanho do GIF com qualidade visual equivalente (SSIM) e executável de 15 MB
  dependem da reescrita em Blood / CI e não têm medida do original aqui.

## Cotejo com as metas da seção 15 da spec

| Medida (§15)                            | Meta                      | Original medido/proxy                                                                 | Situação                                                                                                                                                                                   |
| --------------------------------------- | ------------------------- | ------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Abrir até o primeiro quadro             | 200 ms Win / 300 ms Linux | decodificação JPEG 12 MP 54 ms + render 3,7 ms (proxy)                                | **pendente manual** na janela; o proxy é compatível com a meta                                                                                                                             |
| Memória com prancheta vazia             | 80 MB                     | —                                                                                     | **pendente manual**                                                                                                                                                                        |
| Memória com 20 blocos + GIF 200 q       | 600 MB                    | quadros RGBA de 200 q 450×700 = 240 MiB; sonda de 150 q: +408 MiB de RSS com canvases | **pendente manual**; os números do original mostram por que o teto de cache da reescrita (256 MB / 128 MB) é necessário                                                                    |
| CPU parado                              | 0 quadros                 | —                                                                                     | **pendente manual**                                                                                                                                                                        |
| Desenhar prévia 0,5 MP                  | 4 ms                      | **4,58 ms** (`renderFrame` 567×882, JPEG 12 MP)                                       | **confirmada** como meta apertada e realista; a reescrita precisa ficar ~0,6 ms abaixo do proxy do original                                                                                |
| Ponteiro até a tela                     | 1 quadro / 60 Hz          | —                                                                                     | **pendente manual**                                                                                                                                                                        |
| Enviar textura 450×700                  | 2 ms                      | —                                                                                     | **pendente (Portão G3)**                                                                                                                                                                   |
| JPEG 12 MP até aparecer                 | 150 ms                    | decodificação 54 ms (+ import 52 ms); + render 3,7 ms                                 | **confirmada** (folga confortável no proxy); falta o tempo de janela/WebView2                                                                                                              |
| Exportar PNG 450×700                    | 60 ms                     | **35,2 ms** (card) a **44,7 ms** (JPEG 12 MP)                                         | **confirmada**; o original já cumpre no proxy Node, então 60 ms é piso, não meta difícil                                                                                                   |
| GIF 100 q 450×700 sem alvo, 8 threads   | 1,5 s                     | **1,06 s** com os 4 workers do original; 3,17 s em 1 thread                           | **corrigir**: a meta de 1,5 s em 8 threads é mais frouxa que o original com 4 threads. Sugestão: **≤ 1,0 s** (100 q, 8 threads, mesma máquina); motivo: 1,06 s medido em 4 threads no Node |
| O mesmo GIF com alvo de tamanho         | 4 s                       | — (gifsicle exige WebView2)                                                           | **pendente manual**                                                                                                                                                                        |
| Tamanho do GIF ≤ 90 % do original, SSIM | 90 %                      | baseline do original: 5.227.465 B (150 q) / 3.497.409 B (100 q); corpus 6.388.160 B   | **pendente da reescrita**; a meta continua válida, comparar contra os bytes acima e SSIM                                                                                                   |
| Executável sem auxiliares               | 15 MB                     | —                                                                                     | **pendente / CI da reescrita**                                                                                                                                                             |

Resumo: as metas de tempo de prévia, PNG, JPEG e a maioria das pendências não pedem
correção; a única meta que a medição mostra mal calibrada é a de **GIF 100 quadros
(1,5 s / 8 threads)**, que o original já bate com 4 threads em ~1,06 s. As demais
seguem pendentes de janela/reescrita com o motivo registrado na tabela.
