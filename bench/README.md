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

## Verificação do CLI

`node bench/verify-corpus.mjs ./brejelinha[.exe]` roda o CLI `brejelinha render` sobre o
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
