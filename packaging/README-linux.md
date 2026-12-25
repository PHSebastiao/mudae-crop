# Pacote do Linux (issue #69)

Gera os pacotes Linux do Mudae Crop — tar.gz e AppImage — em duas
variantes, espelhando o desenho do pacote Windows (#68):

| Variante | Conteúdo | Para quem |
|---|---|---|
| `basic` | app + waifu2x Linux (executável e modelos), sem ffmpeg | quem não usa vídeo, ou tem ffmpeg próprio |
| `full` | tudo do basic + `ffmpeg`/`ffprobe` LGPL Linux | instalação completa |

Artefatos: `mudae_crop-<versão>-linux-<variante>.tar.gz` e
`mudae_crop-<versão>-linux-<variante>.AppImage`, mais `SHA256SUMS.txt`.

## Como gerar (GitHub Actions, runner Linux)

Só `workflow_dispatch` (ou push para a branch do ticket) — aba Actions →
"Pacote Linux (issue #69)" → Run workflow, com a versão (a mesma
`VERSION` de `packages/mudae_crop/main.blood`; divergência falha o
empacotamento) e o run do compilador pinado. O workflow:

1. baixa e verifica o `blood` do artefato `blood-linux-x86_64`
   (run 51462803539, BUILD-INFO + SHA-256);
2. compila o wgpu-native econômico do fonte
   (`packaging/build-wgpu-economical.sh`, ver abaixo);
3. roda `blood check/test/lint` e compila o `mudae_crop` contra esse
   prefixo (wrapper `BLOOD_CC`), com smoke `--version` +
   `bench/verify-corpus.mjs`;
4. baixa o `appimagetool` e o runtime estático (sem libfuse2),
   pinados por SHA-256, e roda
   `packaging/package-linux.sh`;
5. fumaça: extrai o tar.gz basic (conteúdo + `--version` pelo lançador)
   e extrai/roda o AppImage full conferindo o ffmpeg empacotado;
6. publica um artefato do run com os 4 pacotes + `SHA256SUMS.txt`.

Quem roda local com um binário e uma libwgpu em mãos pode chamar o
script direto (a partir da raiz):

```bash
packaging/package-linux.sh --exe <binário> --wgpu-lib <libwgpu_native.so> \
  --version 0.1.0 --out-dir <saída> --work-dir <trabalho> \
  --blood-version <v> --blood-commit <c> --git-sha <sha> --run-id <id> \
  --appimagetool <caminho> --appimage-runtime <caminho>
```

## wgpu econômico (8 MiB, não 128 MiB)

A documentação do Blood (pkg/ui/README.md no commit pinado, "Linux: use
less GPU memory") diz que os builds oficiais do wgpu-native v29 reservam
blocos grandes — começando em **128 MiB** no dispositivo e 64 MiB
visíveis à CPU — e que a API C não muda isso. A saída é recompilar do
fonte com uma troca de uma linha em `src/conv.rs`:

```rust
memory_hints: wgt::MemoryHints::MemoryUsage,   // no lugar de Default::default()
```

Os primeiros blocos passam então a **8 MiB / 4 MiB**.
`packaging/build-wgpu-economical.sh` faz isso com o fonte preso
(tag **v29.0.1.1**, commit `6aed5095…`): confere o commit, confere a
linha, aplica a troca, compila (`cargo build --release`) e publica o
prefixo `lib/` + `include/webgpu/` + licenças + `WGPU-BUILD-INFO.txt`.

Por que v29.0.1.1 e não v29.0.0.0: medido no acer (Haswell/mesa hasvk),
a lib compilada da .0.0 não enxerga o adapter Vulkan não-conforme e a
janela não abre ("vulkan found no adapters"); a .1.1 enxerga. A troca
da linha é idêntica nas duas.

O pacote traz essa lib compilada (`lib/libwgpu_native.so` no tar.gz,
`usr/lib/` no AppImage). O binário sai do build linkado contra
`/usr/local/lib` (RUNPATH do `pkg/ui`), mas o lançador põe a pasta
empacotada no `LD_LIBRARY_PATH`, que precede o RUNPATH — a lib do
pacote vence em qualquer máquina, sem patchelf. O SHA-256 da lib
recompilada vai no `BUILD-INFO.json` de cada pacote (o build não é
bit a bit reproduzível entre ambientes; o que fica preso é o fonte +
a troca, conferidos pelo script).

## glibc: conferida na instalação (e o desvio do alvo 2.27)

Critério da spec (§13): glibc **2.27**, "que é o que o Blood declara".
O empacotamento mede, com `objdump -T`, a maior versão `GLIBC_*`
referenciada pelos binários do pacote (app, libwgpu, waifu2x e, no
full, ffmpeg/ffprobe), grava em `BUILD-INFO.json` (`glibc_required`,
mais `glibc_spec_target: "2.27"` e `glibc_spec_met`), e o lançador
(tar.gz e AppRun do AppImage) compara com a glibc da máquina
(`ldd --version`) antes de subir: faltando, ele sai com código 127 e
mensagem clara.

**Exceção honesta:** os binários compilados com o toolchain pinado não
fecham em 2.27. Medido no acer (build local) e esperado no CI
(runner Ubuntu atual): o app referencia `GLIBC_2.34` (`pthread_*` e
`__libc_start_main` — a libpthread fundiu na libc na 2.34) e
`__isoc23_strtol` em `GLIBC_2.38` (símbolo novo do glibc do ambiente
de build); a libwgpu recompilada referencia símbolos de matemática
nas versões do glibc do ambiente que a compilou (no acer, glibc 2.44:
`sin`/`cosh`/`atan2f` etc. em GLIBC_2.43/2.44 — o pacote local mediu
`glibc_required: 2.44`; o do CI, compilado no runner, mede o seu
próprio número). Os auxiliares, por
contraste, são antigos: waifu2x ≤ 2.27, ffmpeg/ffprobe ≤ 2.28,
libwgpu oficial ≤ 2.28. Ou seja: **o piso real do pacote é o do
ambiente de compilação do app**, não 2.27 — para baixar esse piso
seria preciso compilar contra um sysroot glibc antigo, o que não
cabe no toolchain pinado desta rodada. O `BUILD-INFO.json` do
artefato diz o número exato daquela compilação, e o lançador o
exige. Glibc 2.27 continua valendo como alvo declarado da spec,
marcado aqui como exceção explicada (critério 5 da issue).

## Auxiliares e SHA-256 fixado

Mesmo desenho do Windows, com binários Linux pinados em
`packaging/auxiliaries-linux.json`:

- **waifu2x-ncnn-vulkan 20250915** (Linux): zip `848e0fba…`, exe
  `c18f4ec2…`. Licença MIT.
- **ffmpeg n8.1.4-43-gfc652537fd linux64-lgpl** do mesmo autobuild
  datado `autobuild-2026-12-23-12-40`: tar `580b2472…`, ffmpeg
  `637e75f7…`, ffprobe `4fe21573…`. Build **LGPLv3**, estático, sem
  partes GPL. Licença em `licenses/ffmpeg-LGPLv3.txt`.

Conferência em três tempos, como no #68: empacotamento (zip/tar e
executáveis), cruzada com os pinos compilados
(`packages/os/auxiliary.blood`, constantes `*_LINUX_SHA256` — o app
aceita o pino Windows **ou** o Linux de cada papel), e execução (o app
confere a cópia empacotada antes de rodá-la; divergente é pulado).

## Licenças no pacote

Cada pacote traz `licenses/` com `THIRD-PARTY-NOTICES.txt` (gerado dos
pinos), o `LICENSE` MIT do waifu2x, as licenças MIT/Apache-2.0 do
wgpu-native recompilado e, só no full, o `LICENSE.txt` LGPLv3 do
ffmpeg. No AppImage, ficam em `usr/share/mudae_crop/licenses/`.

## Requisitos do sistema (máquina limpa)

Além da glibc conferida pelo lançador, o pacote pressupõe um desktop
Linux comum: driver Vulkan (spec §13), Wayland ou X11, e as
bibliotecas que o binário liga dinamicamente — `libwayland-client`,
`libxkbcommon`, `libxcb`/`libxcb-randr`, `libharfbuzz`, `libfontconfig`,
`libfreetype`, glib/gio (`libglib2.0`) — e, para o waifu2x empacotado,
`libstdc++`/`libgomp`. Só a `libwgpu_native.so` (a econômica) vai
empacotada; o resto é o sistema. O AppImage precisa de FUSE para rodar
direto; sem FUSE, rode com `--appimage-extract-and-run`
(`<arquivo>.AppImage --appimage-extract-and-run --version` para só
conferir) ou extraia com `--appimage-extract` e use o `AppRun`.

## Verificação em máquina limpa (acer, 2026-12-24)

Roteiro executado neste desktop, sem workspace nem toolchain no
ambiente de teste (variáveis limpas, pasta extraída do tar.gz /
AppImage):

1. `tar.gz` basic extraído: `./mudae_crop --version` →
   `mudae_crop 0.1.0`; `ldd bin/mudae_crop.bin` resolve
   `libwgpu_native.so` para a cópia empacotada; `render` de uma imagem
   do corpus exportou um PNG 450×700 válido.
2. AppImage basic: `--appimage-extract-and-run --version` e
   `--appimage-extract` + `AppRun --version` → `mudae_crop 0.1.0`.
3. Glibc: cópia do lançador com o requisito adulterado para 99.99
   recusou subir (código 127, mensagem com a glibc encontrada e a
   exigida) — a conferência de abertura funciona nos dois sentidos.
4. Janela (Wayland, Hyprland, Haswell): com a lib econômica
   v29.0.1.1 empacotada, o app abriu com a imagem do corpus, calculou a
   paleta e mostrou o tour (captura conferida). A lib da v29.0.0.0, no
   mesmo teste, não abriu ("vulkan found no adapters") — foi o que
   separou as duas versões. Consumo na abertura, uma coleta de cada,
   imagem do corpus aberta: econômica RSS 81.264 kB (HWM 83.848 kB,
   VSZ 955.916 kB) contra lib oficial do sistema RSS 82.420 kB
   (HWM 85.044 kB, VSZ 1.013.296 kB). Leitura honesta: nesta UMA
   integrada os blocos de GPU não viram RSS na mesma proporção —
   a evidência do "econômico" é a troca no fonte (8 MiB/4 MiB de
   primeiros blocos, doc do Blood) mais o VSZ ~57 MiB menor; o RSS
   ficou ~1,1 MiB menor, dentro de ruído de coleta única. Pelo
   lançador do tar.gz: RSS 81.440 kB, mesma ordem.

"Máquina limpa Windows" do critério da issue: o pacote Windows já
existe (#68); aqui fica só a nota — não há VM Windows neste acer para
repetir a prova, e o fumaça de instalação do CI do #68 segue valendo.

## Layout do pacote

tar.gz:

```
mudae_crop                  (lançador: glibc + LD_LIBRARY_PATH + MUDAE_CROP_APP_DIR)
bin/mudae_crop.bin
bin/waifu2x-ncnn-vulkan     (+ models-cunet/, models-upconv_7_*/)
bin/ffmpeg  bin/ffprobe     (só na variante full)
lib/libwgpu_native.so       (wgpu econômico recompilado)
README.txt  BUILD-INFO.json
licenses/THIRD-PARTY-NOTICES.txt, waifu2x-ncnn-vulkan-MIT.txt,
          wgpu-native-MIT.txt, wgpu-native-APACHE.txt [, ffmpeg-LGPLv3.txt]
```

AppImage: `AppRun` (o mesmo lançador), `usr/bin/` com o binário e os
auxiliares, `usr/lib/libwgpu_native.so`,
`usr/share/applications/mudae_crop.desktop`,
`usr/share/icons/hicolor/scalable/apps/mudae_crop.svg` e
`usr/share/mudae_crop/` com README, BUILD-INFO e licenças.
