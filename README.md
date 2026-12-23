# Mudae Crop

Editor de cards para [Mudae](https://mudae.fandom.com/wiki/Mudae) — traga imagens, GIFs ou vídeos, enquadre cada um na proporção do card, ajuste borda e nitidez, e exporte um PNG ou GIF pronto para o `$ai`, salvo em disco.

Este repositório abriga a **reescrita nativa em [Blood](https://blood-lang.org)** do app original (Tauri 2 + React/TypeScript, que permanece congelado na branch `master` como referência e baseline). O objetivo: um executável nativo com interface desenhada na GPU, **sem WebView**, rodando em Windows e Linux com o mesmo núcleo — e com desempenho melhor que o original em cada etapa (a prévia de 0,5 MP já renderiza em ~2,6 ms contra a meta de 4 ms; a troca de textura por quadro no Windows caiu de ~2,9 ms para ~0,13 ms com o patch local do `pkg/ui`).

**Estado:** etapa 1 do plano completa (núcleo sem janela: documento, proporções, geometria com gesto, histórico, render Lanczos/LOD, paleta Oklab, configurações/nomes/limites) e a primeira tela no Windows (janela, tema, tela vazia, diálogo nativo). A spec completa e o plano de etapas estão na issue [#27](https://github.com/PHSebastiao/mudae-crop/issues/27); os tickets são sub-issues dela. Regras de trabalho para agentes: [`AGENTS.md`](AGENTS.md).

## Mapa

```
packages/
  mudae_crop/   o app: entry único (sem args abre a janela; `render` é o CLI), telas, tema, i18n (6 idiomas)
  core/         Doc, M1/M2, geometria com gesto, histórico, nomes, settings, limites — caps: nenhuma
  pixels/       render (Lanczos/bicúbica/LOD), nitidez, borda, paleta — caps: .Scheduler
  anim/ gif/ net/ chest/   reservados para as etapas 3 e 5
  os/           serviços do sistema; o único lugar com C (native/)
  ui/           cópia local reduzida do pkg/ui v0.0.19 que o app compila (com o upload persistente)
toolchain/blood/   compilador preso (v0.0.19 @ 0154c82c), builds Windows/Linux, patches/ com README de rebase
tools/g2..g4/      harnesses descartáveis dos portões (janela, upload por quadro, arrastar arquivos)
bench/             corpus de teste (gerado, licença livre) + medidas do original + verify-corpus.mjs
ci/bench-compare.sh   guard de desempenho do CI (compare com a revisão anterior, piso de ruído 100 µs)
```

## Toolchain

O Blood está **preso num commit** (`v0.0.19`, commit `0154c82c`) em `toolchain/blood/versions.env`, e os dois sistemas compilam com builds do **mesmo commit**:

- **Linux:** `bash toolchain/blood/linux-build.sh <destino>` — bootstrap a partir do seed oficial v0.0.19 com ponto fixo auto-hospedado (`B1==B2==B3`).
- **Windows:** `toolchain/blood/linux-emit-ir.sh` (no Linux) + `toolchain/blood/windows-build.ps1` (bootstrap B0→B1→B2 com ponto fixo e MSVC).
- **Patches locais:** `toolchain/blood/patches/` — hoje o `0001` (upload de textura persistente no host Windows). O build aplica a série e registra no `BUILD-INFO.json`; o README de cada patch explica o rebase quando o pin subir.

Os artefatos prontos saem do workflow `blood-windows.yml` (jobs Linux + Windows em paralelo). O CI consome os artefatos do run indicado em `blood_g1_run_id` (default no `.github/workflows/ci.yml`), conferindo versão/commit e SHA-256 contra o `BUILD-INFO.json` — o seed oficial nunca é compilador do CI, só bootstrap.

Para compilar local:

```bash
# Windows: baixe o artefato e coloque no PATH
gh run download <run-id> --repo PHSebastiao/mudae-crop --name blood-windows-x86_64 -D <pasta>

# Linux/WSL: NÃO use /mnt/c (CRLF); clone o repositório dentro do Linux
gh run download <run-id> --repo PHSebastiao/mudae-crop --name blood-linux-x86_64 -D <pasta>
```

## CI

Três jobs a cada push da `blood-rewrite` (e via `workflow_dispatch`):

- **Linux** e **Windows** (`check`, `test`, `lint`, `build`): `blood pkg fetch`, suíte completa, build do executável, `--version` e `bench/verify-corpus.mjs` contra o corpus.
- **Bench compare:** `ci/bench-compare.sh` gera o baseline da revisão anterior num worktree e roda `blood bench --compare`; regressão acima de 10% em `median_ns` falha o job (medianas abaixo de 100 µs ficam fora — piso de ruído). Os benches guardam as metas da spec (§15): prévia 0,5 MP ≤ 4 ms, filtro final do card, custo de nitidez constante por raio.

## Desenvolvimento

```bash
blood pkg fetch                      # dependências do package.lock
blood check && blood test && blood lint
node bench/generate-corpus.mjs       # regenera o corpus de teste (determinístico)
node bench/verify-corpus.mjs <exe>   # confere o CLI contra o corpus
```

- **Entry único:** sem argumentos abre a janela do app; `mudae_crop render <entrada> <saída.png> --ratio ... --mode ...` é o CLI sem janela (útil para testar o núcleo).
- **WSL:** use clang 20 ou mais novo (o 19 tem erro de linker TLS com o Blood) e trabalhe sempre num clone dentro do sistema de arquivos Linux.
- **Corpus:** tudo em `bench/corpus/` é gerado proceduralmente pelo script — nada de arte de terceiros.
