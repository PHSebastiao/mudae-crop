# Blood para Windows — portão G1 (issue #28)

Pipeline que produz `blood.exe` para Windows x86-64 a partir do código-fonte do
[Blood](https://github.com/anomalyco/blood), sem compilar nada à mão, e prova que
um programa Blood novo compila, passa em um teste e roda no Windows.

## Versão presa

Tudo vem de [`versions.env`](versions.env):

| Campo | Valor |
|---|---|
| Blood | v0.0.19 |
| Commit | `0154c82ca169f3809c1c4db43080b37073abb193` |
| Seed Linux | `blood-0.0.19-linux-x86_64.tar.gz`, SHA-256 `1ed9c1a22f26a5de04901a0cd2ac4e5dc86fc74dc1151231d30cc01f88a1b9c8` |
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

O Blood não publica binário pronto para Windows. A pipeline segue a rota
documentada em `docs/windows-bootstrap.md` do próprio Blood: um Linux roda um
compilador Blood e escreve o código intermediário LLVM IR; o Windows só compila
esse IR com Clang/lld-link, gera o primeiro compilador (`blood0.exe`), e usa ele
para construir o compilador real e o `std-store`.

## Como roda

O workflow é [`../.github/workflows/blood-windows.yml`](../../.github/workflows/blood-windows.yml),
só com gatilho manual (`workflow_dispatch`) — não roda em push, PR ou tag, então
não interfere no `release.yml`.

```sh
gh workflow run blood-windows.yml --ref blood-g1
gh run watch
```

1. **Job Linux (`emit-ir`, ubuntu-latest)** chama [`linux-emit-ir.sh`](linux-emit-ir.sh):
   - baixa o fonte do Blood no commit preso e confere `compiler/ir/version.blood`;
   - baixa o seed Linux v0.0.19 e confere o SHA-256;
   - monta o workspace mínimo de bootstrap com `tools/stage-bootstrap-ws.sh` do Blood;
   - compila o stage 1 com o seed no commit preso;
   - o stage 1 emite `blood.drive.main` para `x86_64-pc-windows-msvc` com
     `blood build --emit-ir` (shards `.ll`, fontes C nativas, `MANIFEST.txt`,
     `bootstrap.ps1` e `blood0.res`).
   - sobe o artefato `blood-win-ir`.
2. **Job Windows (`build-windows`, windows-2025)** chama [`windows-build.ps1`](windows-build.ps1):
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
   - grava `BUILD-INFO.json` com hashes, tamanhos e tempos.
   - sobe o artefato `blood-windows-x86_64`.

## Artefato

`blood-windows-x86_64` contém:

- `blood.exe` — compilador Windows x86-64; `--version` deve dizer `blood 0.0.19 ...`;
- `std-store/` — biblioteca padrão selada (fica ao lado do `blood.exe`; o
  compilador a encontra sozinho, sem `BLOOD_STD_STORE`);
- `BUILD-INFO.json` — versão, commit, hashes dos estágios, SHA-256 do
  `blood.exe`, resultado do smoke test;
- `LICENSE`, `UNICODE-LICENSE.txt`, `THIRD-PARTY-NOTICES.md` do Blood.

Se `BLOOD_STD_STORE` não estiver definido, o `blood.exe` procura `std-store/` ao
seu lado. Outra opção é apontar `BLOOD_STD_STORE` para a pasta extraída.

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

O Blood publica binário pronto para Linux (`blood-0.0.19-linux-x86_64.tar.gz`)
e o próprio projeto diz que o Windows x86-64 é experimental. Para desenvolver no
dia a dia sem depender do CI:

1. No WSL2 (Ubuntu 24.04), instale `clang` 16+ e as bibliotecas de sistema que
   o Blood pede (Vulkan/Wayland/X11 etc. para `pkg/ui`).
2. Baixe e verifique o release Linux v0.0.19 pelo
   `.github/release/seed.sh linux-x86_64` do checkout do Blood no commit preso,
   ou baixe `blood-0.0.19-linux-x86_64.tar.gz` e confira o SHA-256 de
   `versions.env`.
3. Compile e rode o projeto Blood dentro do WSL com o `blood` Linux. Para
   gerar um `blood.exe` a partir do WSL, rode
   `bash toolchain/blood/linux-emit-ir.sh /mnt/c/temp/ir-win` e depois o
   `windows-build.ps1` no Windows (ou abra o WSL e execute `bootstrap.ps1` com
   `clang.exe`/`lld-link.exe` e Visual Studio Build Tools acessíveis pelo
   `/mnt/c`).

Se o G1 falhasse no Windows, a recomendação da spec é justamente essa:
desenvolver no Linux (WSL2) e acompanhar as versões do Blood até o suporte
experimental amadurecer.
