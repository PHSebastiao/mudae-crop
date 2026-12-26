# Compilador Blood

`versions.env` prende a versão, o commit e o SHA-256 dos arquivos oficiais da
release do [Blood](https://github.com/anomalyco/blood) para Linux e Windows
x86-64. `install.sh <pasta>` baixa, confere e instala; é o que o CI usa.

## Subir a versão

1. Troque versão, commit e os dois hashes em `versions.env` (o
   `SHA256SUMS.txt` da release).
2. Troque `toolchain` em `workspace.blood` e rode `blood pkg update` com a
   versão nova (`BLOOD_TOOLCHAIN=local`).
3. Leia "Breaking changes" das releases puladas. `blood rewrite --to` aplica
   as trocas mecânicas, mas só roda no Linux e no macOS.
4. `blood check && blood test && blood lint`, o corpus e o CI nos dois
   sistemas.
5. Veja se há correção em `pkg/ui` que interesse ao app: `packages/ui` é uma
   cópia reduzida da 0.0.19 e não sobe com o compilador. O que ela tem de
   diferente está em [`patches/README.md`](patches/README.md).

## Histórico

- **0.0.24**: binário oficial nos dois sistemas; antes o projeto montava o
  próprio compilador, e os artefatos expiravam em 14 dias. `GifReader.frame` e
  `loop_count` viraram funções; `test_deps` precisa listar `verify`; uma view
  que escapava do laço em `gif/optimize.blood` virou cópia. Traz a correção de
  anomalyco/blood#4872 (resultado errado em laços sobre pares, na 0.0.21 e na
  0.0.22).
- **0.0.21** (issue #74) e **0.0.19** (issues #28 e #70): montados aqui.
