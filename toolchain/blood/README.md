# Blood para Windows e Linux — toolchain G1 (issues #28 e #70)

Pipeline que produz, a partir do mesmo commit preso do
[Blood](https://github.com/anomalyco/blood), os dois compiladores usados pelo
projeto:

- `blood-linux-x86_64` — compilador nativo Linux x86-64, bootstrapado a partir
  do seed oficial v0.0.19;
- `blood-windows-x86_64` — compilador Windows x86-64, gerado a partir do IR
  LLVM emitido no Linux e bootstrapado no Windows.

O seed oficial v0.0.19 é **só bootstrap da construção** do compilador Linux
(`linux-build.sh` e o stage 1 do `linux-emit-ir.sh`), não o compilador do dia a
dia no CI. O CI do esqueleto (`ci.yml`) baixa os dois artefatos do mesmo run do
workflow e confere versão, commit, target e SHA-256 pelo `BUILD-INFO.json`.

## Versão presa

Tudo vem de [`versions.env`](versions.env), o pin único da toolchain:

| Campo | Valor |
|---|---|
| Blood | v0.0.19 |
| Commit | `0154c82ca169f3809c1c4db43080b37073abb193` |
| Seed Linux (bootstrap) | `blood-0.0.19-linux-x86_64.tar.gz`, SHA-256 `1ed9c1a22f26a5de04901a0cd2ac4e5dc86fc74dc1151231d30cc01f88a1b9c8` |
| LLVM Windows | 21.1.8 (`clang.exe`, `lld-link.exe`, `LLVM-C.dll`) |

A spec foi escrita lendo o v0.0.19 no commit
`5fe4578751c919d84edf8d6b83ee6e86cc21a44f`, mas esse commit falha no
cross-emit para Windows: o `blood build --emit-ir --target
x86_64-pc-windows-msvc` recusa `fstat` (só Linux/macOS/wasm) alcançável em
`blood_blood.runner.host_temp_fd_dir_id`. O primeiro commit seguinte que
corrige isso — ainda na versão 0.0.19 e com o mesmo seed — é
`0154c82ca169f3809c1c4db43080b37073abb193`
("fix(runner): use DirFd.borrow().fstat() in host_temp_fd_dir_id for Windows
emit (#2544)"). A versão e o motivo ficam registrados em `versions.env`.

Antes da issue #70 o CI usava o seed v0.0.19 (tag) no Linux e o artefato do
`0154c82c` no Windows; o skew reprovava código bom no Linux (run
51441939538) enquanto o Windows aceitava. Agora os dois lados saem do mesmo
commit preso.

## Como roda

O workflow é [`../.github/workflows/blood-windows.yml`](../../.github/workflows/blood-windows.yml)
(título `Blood toolchain (G1)`), só com gatilho manual (`workflow_dispatch`) ou
push para a branch de trabalho `blood-g1` — não roda em tags ou PRs, então não
interfere no `release.yml`.

```sh
gh workflow run blood-windows.yml --ref blood-unify
gh run watch
```

Ele publica três artefatos no mesmo run:

1. **Job Linux (`build-linux`, ubuntu-latest)** chama
   [`linux-build.sh`](linux-build.sh):
   - confere o checkout do fonte do Blood no commit preso e
     `compiler/ir/version.blood`;
   - baixa o seed Linux oficial v0.0.19 e confere o SHA-256 (B0, só bootstrap);
   - monta o workspace mínimo de bootstrap com `tools/stage-bootstrap-ws.sh` do
     Blood;
   - roda os estágios auto-hospedados: o seed compila o fonte preso (B1), B1
     compila o fonte preso (B2) e, se `B1 != B2`, B2 compila o fonte preso (B3),
     exigindo ponto fixo byte a byte (`B1 == B2` ou `B2 == B3`);
   - o compilador final sela o `std-store`;
   - monta a distribuição e testa num diretório/HOME limpos: `blood new hello`,
     `blood load .`, `blood check`, `blood --json test` (1 teste passa),
     `blood build hello.main -o hello` e executa `hello` esperando
     `hello from hello`;
   - grava `BUILD-INFO.json` com versão, commit, hashes dos estágios, SHA-256
     do `blood` e do `hello`, tempos e resultado do smoke;
   - sobe o artefato `blood-linux-x86_64`.
2. **Job Linux (`emit-ir`, ubuntu-latest)** chama
   [`linux-emit-ir.sh`](linux-emit-ir.sh):
   - usa o mesmo fonte/seed presos para compilar o stage 1 com o seed e emiti-lo
     para `x86_64-pc-windows-msvc` com `blood build --emit-ir` (shards `.ll`,
     fontes C nativas, `MANIFEST.txt`, `bootstrap.ps1` e `blood0.res`);
   - sobe o artefato `blood-win-ir`.
3. **Job Windows (`build-windows`, windows-2025)** chama
   [`windows-build.ps1`](windows-build.ps1):
   - baixa/provisiona LLVM 21.1.8 em `C:\blood-ci-tools\llvm-21.1.8` e ativa o
     MSVC + Windows SDK via `vswhere` + `Enter-VsDevShell`;
   - baixa o checkout do Blood no commit preso;
   - roda o `bootstrap.ps1` gerado, que compila os shards `.ll` com `clang.exe` e
     liga `blood0.exe` com `lld-link.exe`;
   - monta o workspace mínimo de bootstrap e roda os estágios
     `B0 -> B1 -> B2` (e `B2 -> B3` se `B1 != B2`), exigindo ponto fixo
     (`B1 == B2` ou `B2 == B3`), PE32+ x86-64 e versão `blood 0.0.19`;
   - constrói o `std-store` selado com o compilador final;
   - monta a distribuição (`blood.exe` + `std-store/` lado a lado), copia para
     fora do checkout e testa: `blood new hello`, `blood load .`, `blood check`,
     `blood --json test` (1 teste passa), `blood build hello.main -o hello.exe`
     e executa `hello.exe` esperando `hello from hello`;
   - grava `BUILD-INFO.json` com hashes, tamanhos e tempos;
   - sobe o artefato `blood-windows-x86_64`.

Os dois compiladores publicados no mesmo run reportam a mesma versão
(`0.0.19`) e foram construídos do mesmo commit (`0154c82c`).

## Artefatos

### `blood-linux-x86_64`

- `blood` — compilador Linux x86-64 (ELF 64-bit); `--version` diz
  `blood 0.0.19 ...`;
- `std-store/` — biblioteca padrão selada (fica ao lado do `blood`, que a
  encontra sozinho sem `BLOOD_STD_STORE`);
- `BUILD-INFO.json` — schema `mudae-crop.blood-toolchain.v1`:
  `blood_version`, `blood_commit`, `seed_tag`, `seed_sha256`,
  `target` (`x86_64-unknown-linux-gnu`), `clang_version`, hashes/tamanhos dos
  estágios `b1`/`b2`/`b3`, `fixed_point`, `stage_seconds`,
  `blood_exe_bytes`, `blood_exe_sha256`, `std_store_files`,
  `std_store_bytes` e o bloco `smoke`;
- `LICENSE`, `UNICODE-LICENSE.txt`, `THIRD-PARTY-NOTICES.md` do Blood.

### `blood-windows-x86_64`

- `blood.exe` — compilador Windows x86-64; `--version` deve dizer `blood 0.0.19 ...`;
- `std-store/` — biblioteca padrão selada (fica ao lado do `blood.exe`; o
  compilador a encontra sozinho, sem `BLOOD_STD_STORE`);
- `BUILD-INFO.json` — versão, commit, hashes dos estágios, SHA-256 do
  `blood.exe`, resultado do smoke test;
- `LICENSE`, `UNICODE-LICENSE.txt`, `THIRD-PARTY-NOTICES.md` do Blood.

Se `BLOOD_STD_STORE` não estiver definido, o `blood`/`blood.exe` procura
`std-store/` ao seu lado. Outra opção é apontar `BLOOD_STD_STORE` para a pasta
extraída.

## CI consumindo os artefatos

O CI do esqueleto ([`../.github/workflows/ci.yml`](../../.github/workflows/ci.yml))
usa `actions/download-artifact` com o run id informado no input
`blood_g1_run_id` do `workflow_dispatch` (ou no `BLOOD_G1_RUN_ID` padrão do
workflow). Os jobs Linux, Windows e Bench baixam os respectivos artefatos do
mesmo run e conferem, contra `toolchain/blood/versions.env`:

- `blood_version`, `blood_commit`, `seed_tag` e `target` no `BUILD-INFO.json`;
- SHA-256 do binário `blood`/`blood.exe` contra `blood_exe_sha256`;
- `--version` do compilador executado.

Os logs dos dois jobs imprimem a mesma versão/commit (`blood_version=0.0.19`,
`blood_commit=0154c82c...`) e o SHA-256 do binário. O seed v0.0.19 não é
baixado pelo `ci.yml`; ele só existe dentro da construção do toolchain. Se o
artefato expirar (retenção de 14 dias), rode o workflow de novo e passe o novo
run id no dispatch.

## Pré-requisitos para rodar localmente no Linux/WSL2

- Linux x86-64 (Ubuntu 24.04 ou WSL2) com AVX2;
- `git`, `curl`, `tar`, `awk`, `sha256sum`, `od`, `python3` e `clang` 16+;
- rede para baixar o fonte preso do Blood e o seed v0.0.19.

```sh
bash toolchain/blood/linux-build.sh /tmp/blood-linux-x86_64
/tmp/blood-linux-x86_64/blood --version
```

O script aceita `BLOOD_SOURCE_DIR=/caminho/do/blood` (checkout no commit preso)
e `BLOOD_WORK_DIR=/caminho/de/trabalho`. O resultado fica em
`/tmp/blood-linux-x86_64` com o mesmo layout do artefato do CI.

## Pré-requisitos para rodar localmente no Windows

- Windows 10/11 x86-64 com AVX2;
- LLVM 21.1.8 (Clang 16+ e `lld-link.exe`, e `LLVM-C.dll` para codegen
  in-process) — o script baixa em `C:\blood-ci-tools\llvm-21.1.8` se faltar;
- Visual Studio Build Tools com a carga "Desenvolvimento para desktop com C++"
  e Windows 10/11 SDK;
- PowerShell 7 (`pwsh`) e Git;
- checkout do Blood no commit preso com fim de linha LF:
  `git clone -c core.autocrlf=false -c core.eol=lf -c core.symlinks=false`.

Passo a passo local (o mesmo que o CI faz):

```sh
# 1. Linux (ou WSL2) — gera o IR
bash toolchain/blood/linux-emit-ir.sh /tmp/ir-win

# 2. Windows (PowerShell 7) — compila e testa
$env:BLOOD_SOURCE_DIR = "C:\src\blood"   # checkout do commit preso
./toolchain/blood/windows-build.ps1 `
    -IrDir "C:\temp\ir-win" `
    -BloodSource "$env:BLOOD_SOURCE_DIR" `
    -OutDir "C:\temp\blood-windows-x86_64"
```

O caminho Linux do `linux-emit-ir.sh` precisa de `git`, `curl`, `tar`, `clang`
16+ e rede para baixar o fonte e o seed. Pode-se reusar um checkout do Blood
com `BLOOD_SOURCE_DIR=/caminho/do/blood` (o HEAD precisa ser o commit preso).

## Alternativa local: WSL2

Para desenvolver no dia a dia sem depender do CI, use o artefato
`blood-linux-x86_64` do run do workflow (ou gere-o localmente com
`linux-build.sh`) e coloque o diretório do `blood` no `PATH`. O seed oficial
v0.0.19 serve só para bootstrapar essa construção; o compilador resultante é
o do commit `0154c82c`.

1. No WSL2 (Ubuntu 24.04), instale `clang` 16+ e as bibliotecas de sistema que
   o Blood pede (Vulkan/Wayland/X11 etc. para `pkg/ui`).
2. Baixe o artefato `blood-linux-x86_64` do run do workflow, ou rode
   `bash toolchain/blood/linux-build.sh /tmp/blood-linux-x86_64` (o script
   baixa e confere o seed v0.0.19 pelo SHA-256 de `versions.env` apenas como
   bootstrap).
3. Compile e rode o projeto Blood dentro do WSL com esse `blood`. Para gerar um
   `blood.exe` a partir do WSL, rode
   `bash toolchain/blood/linux-emit-ir.sh /mnt/c/temp/ir-win` e depois o
   `windows-build.ps1` no Windows (ou abra o WSL e execute `bootstrap.ps1` com
   `clang.exe`/`lld-link.exe` e Visual Studio Build Tools acessíveis pelo
   `/mnt/c`).

Se o G1 falhasse no Windows, a recomendação da spec é justamente essa:
desenvolver no Linux (WSL2) e acompanhar as versões do Blood até o suporte
experimental amadurecer.
