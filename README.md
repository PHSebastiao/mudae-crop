# Brejelinha

Reescrita do editor de cards do Mudae (`mudae-crop`) em [Blood](https://blood-lang.org), nativa
para Windows e Linux. **Brejelinha** é o nome de trabalho. A `master` continua sendo o app
original de referência (Tauri/React v0.4.1, commit `8717dc7`); a branch `blood-rewrite` recebe o
código novo.

- Spec: [issue #27 — Spec: reescrita em Blood (Brejelinha) — Windows e Linux](https://github.com/PHSebastiao/mudae-crop/issues/27)
- PLANO (ordem de construção): [comentário do PLANO na issue #27](https://github.com/PHSebastiao/mudae-crop/issues/27#issuecomment-8005867694)
- Toolchain do Blood (portão G1): [issue #28](https://github.com/PHSebastiao/mudae-crop/issues/28) e [`toolchain/blood/README.md`](toolchain/blood/README.md)
- Régua do original (máquina, corpus e medidas): [issue #34](https://github.com/PHSebastiao/mudae-crop/issues/34) e [`bench/`](bench/README.md)
- Núcleo e render CLI: [issue #35](https://github.com/PHSebastiao/mudae-crop/issues/35)

Estado: **esqueleto da issue #29 + núcleo da issue #35 + primeira tela da issue #43**. Os oito
pacotes da seção 4 da spec existem com as permissões declaradas; `brejelinha.core` já traz
documento, proporções M1, geometria M2 e normalização, `brejelinha.pixels` desenha o card
(renderer simplificado de imagens paradas) e `brejelinha.main` é um executável único: sem
argumentos abre a janela da mesa de luz com a tela vazia; `render` continua o CLI sem janela.
O diálogo nativo de arquivo da tela vazia está em `brejelinha.os.Dialogs` (camada Windows em C);
`brejelinha.anim`, `gif`, `net`, `chest` e o restante de `os` continuam stubs documentados do
que vem nas próximas etapas.

## Estrutura

O workspace Blood é definido em [`workspace.blood`](workspace.blood), com o compilador preso em
`toolchain: "0.0.19"` (o mesmo pin de `toolchain/blood/versions.env`: v0.0.19, commit
`0154c82c`). Os pacotes ficam em `packages/` e seguem as setas da spec §4 (as dependências só
descem). De fora do repositório vêm os pacotes oficiais do Blood travados em
[`package.lock`](package.lock) no ref `v0.0.19` (commit `2d107f13`, hashes blake3 no lock):
`image` e `abi`. O `ui` fica como cópia local em `packages/ui/`: o seed Linux v0.0.19 e o
artefato Windows `0154c82c` calculam o hash de pacote de forma diferente para arquivos
executáveis (corrigido no upstream depois, #734), e o `pkg/ui` oficial tem três scripts `100755`;
um mesmo `package.lock` não passaria nos dois compiladores. A cópia local traz `pkg/ui` e os
submódulos usados (`ui.tokens`, `ui.doc`, `ui.authority`, `ui.handoff`, `ui.render_plan`)
achatados, sem testes, docs, macOS, `kit` nem exemplos, sob a licença MIT do Blood
(`packages/ui/LICENSE`).

No Windows, `packages/ui/win/d3d12_win.c` recebeu o **porte hunk a hunk** do patch local
[`toolchain/blood/patches/0001-pkg-ui-win-persistent-texture-upload.patch`](toolchain/blood/patches/0001-pkg-ui-win-persistent-texture-upload.patch)
(issue #71): a cópia local veio do tag v0.0.19 e diverge do `pkg/ui` do commit preso
`0154c82c` em ~110 linhas de swapchain/waitable, então em vez de substituir o arquivo
(que quebraria a compatibilidade com o resto da cópia reduzida) o patch foi portado por
função. O upload de imagem e de textura externa agora mantém textura e anel de staging
persistentes, submete a cópia num command list dedicado e só espera o fence do slot
do anel sendo reutilizado; mudança de forma/formato continua no caminho lento seguro.

| Pacote | Pasta | Conteúdo | `caps` |
|---|---|---|---|
| `brejelinha` | `packages/brejelinha/` | `main` (janela do app sem argumentos e CLI `render`), tema da mesa de luz, tela vazia (`app`), i18n; demais telas e fila de tarefas depois | `.Env .Fs .Process .Scheduler .Stdio` (as que os serviços e o CLI pedem) |
| `brejelinha.core` | `packages/core/` | documento, geometria, proporções, normalização; prancheta, desfazer, nomes, configurações, histórico depois | nenhuma (`[]`) |
| `brejelinha.pixels` | `packages/pixels/` | desenho do quadro, nitidez, borda, paleta | `.Scheduler` |
| `brejelinha.anim` | `packages/anim/` | leitores de GIF/WebP/APNG, linha do tempo, cache de quadros | `.Scheduler` |
| `brejelinha.gif` | `packages/gif/` | redução de cores, diferença entre quadros, LZW, busca pelo alvo | `.Scheduler` |
| `brejelinha.net` | `packages/net/` | montagem de pedidos e leitura de respostas HTTP sobre o serviço `Http` | nenhuma (`[]`) |
| `brejelinha.chest` | `packages/chest/` | API do Image Chest e estado do envio em lote | nenhuma (`[]`) |
| `brejelinha.os` | `packages/os/` | definição dos serviços e camadas Windows/Linux, único lugar com C próprio; `Dialogs` (diálogo nativo de arquivo) | `.Env .Fs .Process` + C (`ffi`) |
| `ui` (cópia local) | `packages/ui/` | cópia reduzida do `pkg/ui` oficial v0.0.19 (Blood, MIT): janela, cena, layout, render, canvas, tokens e `FakeShell`; C nativo de Windows/Linux | `[]` + C (`ffi`) |

`brejelinha.net` e `brejelinha.chest` falam pelo contrato `brejelinha.os.Http` sem herdar as
capabilities da camada de sistema; a única fonte de disco/processo/ambiente/C é
`packages/os/native/` (`brejelinha_os.c` com a ABI mínima e `brejelinha_dialogs.c` com o
`IFileOpenDialog` do Windows). Capabilities e `allow_ffi`: o pacote `brejelinha` declara
`Dep { name: "ui", caps: [], allow_ffi: true }` (o `ui` é membro local do workspace; o callback
de relayout ao vivo é interno a ele) e mantém `.Env .Fs .Process .Scheduler .Stdio`. O
`ui.desktop` não entra na árvore de dependências porque o pacote externo de `.Blood` v0.0.19
não linka no alvo MSVC com o compilador preso `0154c82c`: o `win/desktop_win.c` inclui
`<wchar.h>`, que no Windows SDK inclui `<intrin.h>` com `__asm__`, e o scanner de pacote externo
do Blood recusa o arquivo. O diálogo nativo ficou na camada C de `brejelinha.os.Dialogs`, com a
mesma chamada `IFileOpenDialog` que o `ui.desktop` usa.

### Núcleo (`brejelinha.core`)

Regras puras, sem capabilities, em `packages/core/`:

- `Ratio` — os 13 presets da M1 (Mudae 9:14 e 14:9, 4:5, 3:4, 2:3, 1:1, 16:9, 21:9 e as
  inversas) mais `Custom { w, h }`; `invert`, `from_sides`, `parse`, `value`, `label` e
  `card_size` (Carta 225×350 / 450×700 e deitada).
- `ScaleMode` — `Fit` (Cobrir), `Pad` (Conter), `FullWidth`, `FullHeight`.
- `RectF`/`SizeF` e geometria base dos quatro modos, com `clamp_rect` no zoom mínimo `Fit/8` e
  limites de modo; rotação por trimestres e teto de saída de 4096 px.
- `Crop { rect, mode, quarter_turns }`, `OutSize { Native, Card { scale }, Custom { w, h,
  locked } }`, `Rgb`, `Border`, `Upscale`, `Span`, `Speed`, `FrameEdit` e `SourceInfo { width,
  height, frames }`.
- `Doc` com os dez campos da seção 5, `@derive(Eq)`, **sem pixels** (`Vec<u8>` ou imagem não
  aparecem no tipo).
- `Doc.normalize(source)` é a única função que corrige valores fora do intervalo: proporção
  personalizada zerada/reduzida, recorte inválido ou fora dos limites, `quarter_turns % 4`,
  nitidez até 100, `Upscale.denoise` 0–3 e escala 1/2/4, `Speed` 25–400%, `trim` dentro dos
  quadros (e `None` em paradas), `FrameEdit` fora do intervalo descartado e atraso 20–655350 ms,
  `OutSize` limitado a 4096 px (com proporção preservada quando `locked`). É idempotente.

### Renderer (`brejelinha.pixels`)

`render_card(source, doc)` sobre o pacote oficial `image`; `Doc.output_size()` resolve o PNG
final (Native usa o recorte arredondado e o teto de 4096 px; Card usa a Carta do Mudae; Custom
usa lados normalizados). O desenho desta entrega é o renderer simplificado da issue #35:
`image.resample(..., .Bilinear)` sobre a origem inteira e composição do recorte com
preenchimento (alfa composto sobre a cor de pad; rotação de 90° é cópia de pixels). Ficam para
a #37/#38/#41:

- Lanczos/bicúbica, alfa pré-multiplicado na redução, pirâmide de versões reduzidas, SIMD de 8
  pixels e paralelismo por faixas de linhas;
- `border`, `sharpness` e `upscale` já existem no `Doc` e são normalizados, mas ainda não são
  aplicados no PNG;
- gravação atômica por temporário e renomeio, nome sem sobrescrever e limite de 30 MB;
- animação/vídeo (o CLI lê imagem parada; GIF/WebP usam o primeiro quadro pelo `image.decode`).

## App: janela, tema e tela vazia

`brejelinha` sem argumentos abre a primeira tela do app (issue #43):

- **Janela:** 1200×800 lógicos, mínimo 960×640 (`ui.SurfaceMode.Standard` com `min_w_pt`/
  `min_h_pt`), barra de título do sistema e tema nativo escuro; o `pkg/ui` não oferece janela
  sem moldura. A janela é aberta com `ui.Window.open` (`ui.tokens.Theme.Dark`) e o nome
  "Brejelinha".
- **Tema (`packages/brejelinha/theme.blood`):** tokens da spec §12 em sRGB `0xRRGGBB`:
  `bg` `#15141a` (janela), `panel` `#1a1920`, `text` `#ece9f2`, `text_dim` `#c3becd`,
  `text_faint` `#948fa2`, `line_control` `#726d80`, `line` `#2b2934`, `raised` `#24222c`,
  `bg_deep` `#100f15`, `accent` `#f4f1f9` com texto `accent_ink` `#17151c`, `focus` `#a99bf5`,
  `danger` `#ff8a9a`, `ok` `#9be3c0`, `warn` `#f0c674`; cantos 6/8/12, corpo 13, rótulo 12,
  seção 11, foco 2 px e espaçamento em múltiplos de 4.
- **Tela vazia (`packages/brejelinha/app.blood`):** retângulo 9:14 tracejado no centro
  (270×420, linha de 1,5 pt `line_control`, traço de 9 pt com 55% de preenchimento via
  `ui.canvas`), o convite "Solte, cole ou abra uma imagem" (chave nova `EmptyInvite` nos seis
  catálogos) e o botão `Abrir` (`AppOpen`), com alvo de 36 pt de altura, fundo `accent` e texto
  `accent_ink`. Ctrl+O (`Mods { cmd: true }`, o modificador primário em Windows/Linux) dispara
  o mesmo pedido. O idioma vem da etiqueta nativa do Windows
  (`brejelinha.os.system_language_tag`, `GetUserDefaultLocaleName`) com queda para o ambiente
  POSIX, e todo texto é resolvido pelo `Active` no desenho.
- **Diálogo nativo:** o botão apenas marca `open_requested` em `on`; o laço da janela chama
  `brejelinha.os.Dialogs.open_file` (título `DialogOpenMedia`, filtro `DialogMediaFilter`,
  extensões de mídia) e guarda o primeiro caminho escolhido em `State.picked_path`, mostrado
  discreto em `text_faint` sob o botão. Cancelar mantém o caminho anterior; falha vira
  `AppOpenDialogFailed` em `danger`. Nada é importado ainda (issue #45).
- **Redesenho por evento:** o laço usa `sh.poll_window` com espera longa (`IDLE_WAIT_MS`),
  `route_event_with` e só chama `step_host_with`/`present` quando há evento; parada, a janela
  não apresenta quadro nenhum. Os testes sem janela (`ui.Scene` + `ui.FakeShell` +
  `ui.OutlineText`) verificam geometria 9:14, textos por idioma, clique/Ctrl+O, diálogo com
  camadas de teste (sucesso, cancelamento e falha) e o repouso com `sh.presented == 1`.
- **Diagnóstico:** `BREJELINHA_DIAG=1` faz o app escrever em stderr `window open=... open_ms=...`,
  cada `present n=...` com o tempo desde a abertura e o resumo de saída `exit frames=...`;
  sem a variável, nada é escrito.

Conferência manual (ressalva, como no G2): aparência visual da janela e a sensação do diálogo
nativo com mouse/teclado físico não são automatizadas; o teste de UI cobre a lógica sem GPU e o
probe local confere janela 1200×800, título, diálogo nativo e repouso.

## CLI `brejelinha render`

`packages/brejelinha/main.blood` é o executável único: sem argumentos abre a janela do app;
com `render` continua o CLI sem janela que decodifica a imagem, normaliza o `Doc`, desenha o
card e grava o PNG.

```sh
brejelinha                                      # abre a janela do app
brejelinha render <input> <output.png> [options]
brejelinha --help
brejelinha --version
```

Opções:

- `--ratio <W:H|mudae|mudae-landscape|square>` — proporção da moldura (padrão `9:14`);
- `--invert` — vira a proporção (inclusive a personalizada);
- `--mode <mode>` — `fit|pad|full-width|full-height` (padrão `fit`), com aliases `cover`,
  `contain`, `width`, `height` e `cobrir`, `conter`, `largura`, `altura`;
- `--out <size>` — `native|card1|card2|<W>x<H>` (padrão `native`; `native` usa o recorte
  arredondado e o teto de 4096 px; `WxH` é personalizado sem trava de proporção);
- `--pad <RRGGBB>` — cor de preenchimento dos modos que pintam fundo (padrão `FFFFFF`).

Entrada: PNG, JPEG, GIF (primeiro quadro), WebP, BMP, QOI, PPM pelo `image.decode`; saída
sempre PNG. Códigos de saída: `0` sucesso, `1` falha de leitura/decodificação/escrita, `2` uso
inválido.

## Desenvolvimento

O compilador preso é o **Blood 0.0.19**, commit
`0154c82ca169f3809c1c4db43080b37073abb193`. O seed oficial Linux v0.0.19 é só o bootstrap da
construção do compilador; os dois sistemas usam os artefatos construídos do mesmo commit. Os
comandos do dia a dia são os mesmos nos dois sistemas, a partir da raiz do repositório:

```sh
blood pkg fetch                                 # baixa image e ui (e transitivas) do package.lock
blood check
blood test
blood lint
blood build brejelinha.main -o ./brejelinha     # no Windows: -o ./brejelinha.exe
./brejelinha                                      # abre a janela (Windows/lado gráfico)
BREJELINHA_DIAG=1 ./brejelinha                    # opcional: tempos e quadros em stderr
./brejelinha render bench/corpus/png-9x14-portrait-450x700.png out.png \
    --ratio 9:14 --mode fit
node bench/verify-corpus.mjs ./brejelinha       # confere o IHDR de 22 casos do corpus
blood bench --save base                         # gera .blood/bench/base.jsonl
blood bench --compare base                      # falha (exit 2) em regressão além do portão
```

`bench/verify-corpus.mjs` roda o CLI construído sobre `bench/corpus/` (caminhos resolvidos a
partir da raiz do repositório, independente do diretório atual) e confere as dimensões de cada
PNG gerado: as nove imagens nas próprias proporções M1, os quatro modos M2, `--invert`,
proporção personalizada, cores de pad, `card1`/`card2`/`WxH` e os decoders JPEG/GIF.

O [`blood-lint.json`](blood-lint.json) suprime só `unwired_export` enquanto a API de i18n não é
ligada às telas (o framework da #42 já é público e testado); o restante do lint julga o código
normalmente.

- **Linux/WSL2:** baixe o artefato `blood-linux-x86_64` do workflow Blood toolchain (run verde
  `51449870448`) e coloque o diretório no `PATH`, ou gere-o localmente com
  `bash toolchain/blood/linux-build.sh /tmp/blood-linux-x86_64` (precisa de `clang` 16+; o
  script usa o seed v0.0.19 só como bootstrap e confere o ponto fixo).
- **Windows:** baixe o artefato `blood-windows-x86_64` do mesmo workflow (run verde
  `51449870448`) ou gere-o com `toolchain/blood/linux-emit-ir.sh` +
  `toolchain/blood/windows-build.ps1` (veja [`toolchain/blood/README.md`](toolchain/blood/README.md)).
  Precisa de LLVM (clang/lld-link 16+) e MSVC/Windows SDK no `PATH`/ambiente.

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) dispara em push para `blood-rewrite` e
`blood-skeleton`, em PR para `blood-rewrite` e por `workflow_dispatch`. O workflow de release
antigo (`release.yml`, tags `v*`) saiu da branch; push na branch não publica release.

- **Linux (`check`, `test`, `lint`, `build`):** baixa o artefato `blood-linux-x86_64` do run
  `51449870448` do workflow Blood toolchain (`blood-windows.yml`) via `actions/download-artifact`,
  confere versão/commit/seed/target e o SHA-256 do `blood` contra o `BUILD-INFO.json`, e roda
  `blood pkg fetch`, `blood check`, `test`, `lint`, compila `brejelinha.main`, confere
  `--version` e roda `bench/verify-corpus.mjs`. O seed v0.0.19 não é usado como compilador
  no CI, só como bootstrap da construção do artefato.
- **Windows (`check`, `test`, `lint`, `build`):** baixa o artefato `blood-windows-x86_64` do
  mesmo run `51449870448` do workflow Blood toolchain (`blood-windows.yml`) via
  `actions/download-artifact`, confere versão/commit/seed/target e o SHA-256 de `blood.exe`
  contra o `BUILD-INFO.json`, e roda os mesmos comandos (com `pkg fetch`, `lint` e
  `verify-corpus.mjs`) com LLVM/MSVC do runner. Escolhemos baixar os artefatos em vez de rodar
  o toolchain a cada push porque a construção leva ~30 min (Linux ~16 min + Windows ~23 min em
  paralelo); os artefatos têm retenção de 14 dias do GitHub Actions. Se expirarem, rode
  `blood-windows.yml` de novo e passe o novo run ID no input `blood_g1_run_id` do
  `workflow_dispatch` (ou ajuste `BLOOD_G1_RUN_ID` no workflow).
- **Bench (`blood bench --compare`):** baixa o mesmo `blood-linux-x86_64` do run acima e usa
  [`ci/bench-compare.sh`](ci/bench-compare.sh) para gerar o baseline da revisão anterior no
  mesmo runner (`git worktree`, com `--hw`; cada árvore com `package.lock` roda
  `blood pkg fetch` antes) e rodar `blood bench --compare` na revisão atual; o job habilita os
  contadores de performance do
  Linux (`perf_event_paranoid=1`). Qualquer regressão que o `--compare` reprove (exit 2) falha o
  job; no Blood 0.0.19 o portão determinístico de instruções é 3%, alocações/cópias têm limites
  próprios e parede/RSS entram como suspeita acima de 10% (confirmação em 3 passadas, 12% para
  parede). Em runners sem PMU (que devolvem `insts` nulo), o script também compara `median_ns`
  entre as duas execuções e falha acima de 10% de piora. O placeholder é
  `brejelinha.core.bench_skeleton_loop`; a Etapa 1 troca por benchmarks reais de
  render/paleta/PNG/GIF. No primeiro push de uma branch sem esqueleto na revisão anterior, o
  script salva o baseline inicial e avisa (o `--compare` passa a valer no push seguinte).
