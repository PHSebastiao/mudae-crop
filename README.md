# Brejelinha

Reescrita do editor de cards do Mudae (`mudae-crop`) em [Blood](https://blood-lang.org), nativa
para Windows e Linux. **Brejelinha** é o nome de trabalho. A `master` continua sendo o app
original de referência (Tauri/React v0.4.1, commit `8717dc7`); a branch `blood-rewrite` recebe o
código novo.

- Spec: [issue #27 — Spec: reescrita em Blood (Brejelinha) — Windows e Linux](https://github.com/PHSebastiao/mudae-crop/issues/27)
- PLANO (ordem de construção): [comentário do PLANO na issue #27](https://github.com/PHSebastiao/mudae-crop/issues/27#issuecomment-8005867694)
- Toolchain do Blood (portão G1): [issue #28](https://github.com/PHSebastiao/mudae-crop/issues/28) e [`toolchain/blood/README.md`](toolchain/blood/README.md)
- Régua do original (máquina, corpus e medidas): [issue #34](https://github.com/PHSebastiao/mudae-crop/issues/34) e [`bench/`](bench/README.md)

Estado desta branch: **esqueleto da issue #29**. Só existem os oito pacotes da seção 4 da spec,
com as permissões declaradas, stubs documentados do que vem nas próximas etapas, um teste por
pacote e o CI de `check`/`test`/`build` + gancho de `blood bench --compare`.

## Estrutura

O workspace Blood é definido em [`workspace.blood`](workspace.blood), com o compilador preso em
`toolchain: "0.0.19"` (o mesmo pin de `toolchain/blood/versions.env`: v0.0.19, commit
`0154c82c`). Os pacotes ficam em `packages/` e seguem as setas da spec §4 (as dependências só
descem):

| Pacote | Pasta | Conteúdo | `caps` |
|---|---|---|---|
| `brejelinha` | `packages/brejelinha/` | `main`, telas, mensagens, fila de tarefas, tema, textos | `.Env .Fs .Process .Scheduler` (as que os serviços pedem) |
| `brejelinha.core` | `packages/core/` | documento, geometria, proporções, prancheta, desfazer, nomes, configurações, histórico | nenhuma (`[]`) |
| `brejelinha.pixels` | `packages/pixels/` | desenho do quadro, nitidez, borda, paleta | `.Scheduler` |
| `brejelinha.anim` | `packages/anim/` | leitores de GIF/WebP/APNG, linha do tempo, cache de quadros | `.Scheduler` |
| `brejelinha.gif` | `packages/gif/` | redução de cores, diferença entre quadros, LZW, busca pelo alvo | `.Scheduler` |
| `brejelinha.net` | `packages/net/` | montagem de pedidos e leitura de respostas HTTP sobre o serviço `Http` | nenhuma (`[]`) |
| `brejelinha.chest` | `packages/chest/` | API do Image Chest e estado do envio em lote | nenhuma (`[]`) |
| `brejelinha.os` | `packages/os/` | definição dos serviços e camadas Windows/Linux, único lugar com C | `.Env .Fs .Process` + C (`ffi`) |

`brejelinha.net` e `brejelinha.chest` falam pelo contrato `brejelinha.os.Http` sem herdar as
capabilities da camada de sistema; a única fonte de disco/processo/ambiente/C é
`packages/os/native/brejelinha_os.c` (stub mínimo da ABI, com o teste de FFI).

## Desenvolvimento

O compilador preso é o **Blood 0.0.19**, commit
`0154c82ca169f3809c1c4db43080b37073abb193`. O seed oficial Linux v0.0.19 é só o bootstrap da
construção do compilador; os dois sistemas usam os artefatos construídos do mesmo commit. Os
comandos do dia a dia são os mesmos nos dois sistemas, a partir da raiz do repositório:

```sh
blood check
blood test
blood build brejelinha.main -o ./brejelinha
blood bench --save base        # gera .blood/bench/base.jsonl
blood bench --compare base     # falha (exit 2) em regressão além do portão
```

- **Linux/WSL2:** baixe o artefato `blood-linux-x86_64` do workflow Blood toolchain (run verde
  `51431263435`) e coloque o diretório no `PATH`, ou gere-o localmente com
  `bash toolchain/blood/linux-build.sh /tmp/blood-linux-x86_64` (precisa de `clang` 16+; o
  script usa o seed v0.0.19 só como bootstrap e confere o ponto fixo).
- **Windows:** baixe o artefato `blood-windows-x86_64` do mesmo workflow (run verde
  `51431263435`) ou gere-o com `toolchain/blood/linux-emit-ir.sh` +
  `toolchain/blood/windows-build.ps1` (veja [`toolchain/blood/README.md`](toolchain/blood/README.md)).
  Precisa de LLVM (clang/lld-link 16+) e MSVC/Windows SDK no `PATH`/ambiente.

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) dispara em push para `blood-rewrite` e
`blood-skeleton`, em PR para `blood-rewrite` e por `workflow_dispatch`. O workflow de release
antigo (`release.yml`, tags `v*`) saiu da branch; push na branch não publica release.

- **Linux (`check`, `test`, `build`):** baixa o artefato `blood-linux-x86_64` do run
  `51431263435` do workflow Blood toolchain (`blood-windows.yml`) via `actions/download-artifact`,
  confere versão/commit/seed/target e o SHA-256 do `blood` contra o `BUILD-INFO.json` e roda
  `blood check`, `test`, compila `brejelinha.main` e executa o binário (exit 0). O seed v0.0.19
  não é usado como compilador no CI, só como bootstrap da construção do artefato.
- **Windows (`check`, `test`, `build`):** baixa o artefato `blood-windows-x86_64` do mesmo run
  `51431263435` do workflow Blood toolchain (`blood-windows.yml`) via
  `actions/download-artifact`, confere versão/commit/seed/target e o SHA-256 de `blood.exe`
  contra o `BUILD-INFO.json`, e roda os mesmos comandos com LLVM/MSVC do runner. Escolhemos
  baixar os artefatos em vez de rodar o toolchain a cada push porque a construção leva ~30 min
  (Linux ~12 min + Windows ~20 min em paralelo); os artefatos têm retenção de 14 dias do GitHub
  Actions. Se expirarem, rode `blood-windows.yml` de novo e passe o novo run ID no input
  `blood_g1_run_id` do `workflow_dispatch` (ou ajuste `BLOOD_G1_RUN_ID` no workflow).
- **Bench (`blood bench --compare`):** baixa o mesmo `blood-linux-x86_64` do run acima e usa
  [`ci/bench-compare.sh`](ci/bench-compare.sh) para gerar o
  baseline da revisão anterior no mesmo runner (`git worktree`, com `--hw`) e rodar
  `blood bench --compare` na revisão atual; o job habilita os contadores de performance do
  Linux (`perf_event_paranoid=1`). Qualquer regressão que o `--compare` reprove (exit 2) falha o
  job; no Blood 0.0.19 o portão determinístico de instruções é 3%, alocações/cópias têm limites
  próprios e parede/RSS entram como suspeita acima de 10% (confirmação em 3 passadas, 12% para
  parede). Em runners sem PMU (que devolvem `insts` nulo), o script também compara `median_ns`
  entre as duas execuções e falha acima de 10% de piora. O placeholder é
  `brejelinha.core.bench_skeleton_loop`; a Etapa 1 troca por benchmarks reais de
  render/paleta/PNG/GIF. No primeiro push de uma branch sem esqueleto na revisão anterior, o
  script salva o baseline inicial e avisa (o `--compare` passa a valer no push seguinte).
