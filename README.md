<p align="center">
  <img src="packaging/mudae_crop.svg" width="88" height="88" alt="Mudae Crop">
</p>

<h1 align="center">Mudae Crop</h1>

<p align="center">
  Editor local que transforma imagens, GIFs e vídeos em cards para o <a href="https://mudae.fandom.com/wiki/Mudae">Mudae</a>.<br>
  <strong>Windows 10/11</strong> · <strong>Linux</strong> (Wayland e X11)
</p>

## O que faz

- **Traz** imagens, GIFs e vídeos por arquivo, arrastar e soltar ou Ctrl+V, vários de uma vez.
- **Enquadra** cada um na proporção do card, com zoom, rotação e moldura ajustável; o recorte já nasce em cima do rosto do personagem quando encontra um.
- **Ajusta** borda (com a paleta de cores tirada da própria imagem) e nitidez, e amplia com waifu2x.
- **Edita GIFs**: trecho, velocidade, quadros e otimização para caber num tamanho.
- **Exporta** PNG ou GIF, um card ou todos, ou **envia** ao Image Chest. Com o nome do personagem no card, copia o comando `$ai` pronto.
- **Continua de onde parou**: se o app fechar no meio, a prancheta volta com os ajustes.

Em português, inglês, espanhol, russo, japonês e chinês. Tudo roda no seu computador: a rede só é usada para enviar ao Image Chest, e para procurar versão nova quando você aperta o botão.

## Instalação

Baixe em [Releases](https://github.com/PHSebastiao/mudae-crop/releases/latest):

| Sistema | Arquivo |
|---|---|
| Windows | `mudae_crop-<versão>-windows-full-setup.exe` (instalador) ou `…-full.zip` (portátil) |
| Linux | `mudae_crop-<versão>-linux-full.AppImage` ou `…-full.tar.gz` |

- As variantes `basic` são menores e vêm sem ffmpeg: sem ele instalado no sistema, não abrem vídeos.
- O instalador não é assinado, então o SmartScreen do Windows pode avisar.
- Requer processador x86-64 com AVX2. No Linux, também um driver Vulkan.

**Vindo da 0.4.1 ou anterior:** o instalador oferece remover o app antigo. Na primeira abertura, as configurações, o histórico e o token do Image Chest passam para a versão nova.

## O projeto

É um executável nativo escrito em [Blood](https://blood-lang.org), com interface desenhada na GPU e sem WebView. A versão original (Tauri 2 + React), até a 0.4.1, está na tag [`tauri-original`](https://github.com/PHSebastiao/mudae-crop/tree/tauri-original). A spec da reescrita está na issue [#27](https://github.com/PHSebastiao/mudae-crop/issues/27).

## Mapa

```
packages/
  mudae_crop/   o app: entry único (sem args abre a janela; `render` é o CLI), telas, tema, i18n (6 idiomas)
  core/         Doc, M1/M2, geometria com gesto, histórico, nomes, settings, limites — caps: nenhuma
  pixels/       render (Lanczos/bicúbica/LOD), nitidez, borda, paleta, detector de rosto — caps: .Scheduler
  anim/ gif/ net/ chest/   GIF e quadros, rede e envio ao Image Chest
  os/           serviços do sistema; o único lugar com C (native/)
  ui/           cópia local reduzida do pkg/ui v0.0.19 que o app compila (com o upload persistente)
toolchain/blood/   compilador preso (versão e SHA-256) e o script que o instala
tools/g2..g4/      harnesses descartáveis dos portões (janela, upload por quadro, arrastar arquivos)
bench/             corpus de teste (gerado, licença livre) + medidas do original + verify-corpus.mjs
ci/bench-compare.sh   guard de desempenho do CI (compare com a revisão anterior, piso de ruído 100 µs)
```

## Toolchain

O compilador é o binário oficial do Blood, preso por versão e SHA-256 em [`toolchain/blood/versions.env`](toolchain/blood/versions.env). O CI e a sua máquina usam o mesmo script (Linux ou Git Bash):

```bash
bash toolchain/blood/install.sh <pasta>   # imprime a pasta do executável; ponha no PATH
```

No Windows também são necessários o LLVM (`clang` e `lld-link`) e o Windows SDK. No WSL, não use `/mnt/c` (CRLF): clone o repositório dentro do Linux.

## CI

Três jobs a cada push da `master` (e via `workflow_dispatch`):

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
