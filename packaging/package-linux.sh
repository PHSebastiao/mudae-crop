#!/bin/bash
# Empacotamento Linux do Mudae Crop (issue #69, spec §3 S5 / §13 / §14).
#
# Espelha o desenho do pacote Windows (#68): duas variantes — basic (com
# waifu2x Linux, sem ffmpeg: origem de vídeo desligada) e full (com
# ffmpeg/ffprobe LGPL Linux) — cada uma como tar.gz e AppImage. Os
# auxiliares entram pinados por SHA-256 (packaging/auxiliaries-linux.json)
# e são cruzados com os pinos compilados em packages/os/auxiliary.blood.
#
# O app é linkado contra libwgpu_native.so (RUNPATH /usr/local/lib no
# build). O pacote traz a sua própria libwgpu — a compilada com a opção
# econômica de packaging/build-wgpu-economical.sh (primeiros blocos de
# 8 MiB/4 MiB em vez de 128 MiB/64 MiB) — em lib/ (tar.gz) ou usr/lib/
# (AppImage); o lançador coloca esse diretório no LD_LIBRARY_PATH, que
# precede o RUNPATH, então a lib empacotada vence em qualquer máquina.
# O lançador também confere a glibc do sistema contra a maior versão
# exigida pelos binários do pacote (BUILD-INFO.json: glibc_required) e
# recusa subir com mensagem clara se faltar.
#
# Uso (a partir da raiz do repo):
#   packaging/package-linux.sh --exe <binário> --wgpu-lib <libwgpu_native.so> \
#     --version 0.1.0 --out-dir <saída> --work-dir <trabalho> \
#     --blood-version <v> --blood-commit <c> --git-sha <sha> --run-id <id> \
#     [--appimagetool <caminho>] [--appimage-runtime <caminho>] [--skip-appimage]
set -euo pipefail

EXE=""; WGPU_LIB=""; VERSION=""; OUT_DIR=""; WORK_DIR=""
BLOOD_VERSION=""; BLOOD_COMMIT=""; GIT_SHA=""; RUN_ID=""
APPIMAGETOOL=""; APPIMAGE_RUNTIME=""; SKIP_APPIMAGE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --exe) EXE=$2; shift 2;;
    --wgpu-lib) WGPU_LIB=$2; shift 2;;
    --version) VERSION=$2; shift 2;;
    --out-dir) OUT_DIR=$2; shift 2;;
    --work-dir) WORK_DIR=$2; shift 2;;
    --blood-version) BLOOD_VERSION=$2; shift 2;;
    --blood-commit) BLOOD_COMMIT=$2; shift 2;;
    --git-sha) GIT_SHA=$2; shift 2;;
    --run-id) RUN_ID=$2; shift 2;;
    --appimagetool) APPIMAGETOOL=$2; shift 2;;
    --appimage-runtime) APPIMAGE_RUNTIME=$2; shift 2;;
    --skip-appimage) SKIP_APPIMAGE=1; shift;;
    *) echo "argumento desconhecido: $1" >&2; exit 1;;
  esac
done
for v in EXE WGPU_LIB VERSION OUT_DIR WORK_DIR; do
  eval "[ -n \"\${$v}\" ]" || { echo "--${v,,} é obrigatório" >&2; exit 1; }
done
[ -f "$EXE" ] && [ -f "$WGPU_LIB" ] || { echo "exe/wgpu-lib não encontrado" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 é necessário" >&2; exit 1; }

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO"

json_get() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' \
  packaging/auxiliaries-linux.json "$1"; }
sha_of() { sha256sum "$1" | awk '{print $1}'; }
assert_sha() { # arquivo esperado rotulo
  actual=$(sha_of "$1")
  [ "$actual" = "$2" ] || { echo "SHA-256 divergente em $3: $actual != $2 ($1)" >&2; exit 1; }
  echo "ok sha256 $3" >&2
}

# --- versão do pacote = a do código (fonte única em main.blood) -----------
grep -q "VERSION: str = \"$VERSION\"" packages/mudae_crop/main.blood \
  || { echo "versão $VERSION não é a VERSION de packages/mudae_crop/main.blood" >&2; exit 1; }

# --- pinos Linux e conferência cruzada com o código compilado -------------
W_VER=$(json_get "d['waifu2x']['version']")
W_URL=$(json_get "d['waifu2x']['url']")
W_ZIP_SHA=$(json_get "d['waifu2x']['zip_sha256']")
W_EXE_SHA=$(json_get "d['waifu2x']['exe_sha256']")
F_VER=$(json_get "d['ffmpeg']['version']")
F_URL=$(json_get "d['ffmpeg']['url']")
F_ZIP_SHA=$(json_get "d['ffmpeg']['zip_sha256']")
F_FF_SHA=$(json_get "d['ffmpeg']['ffmpeg_exe_sha256']")
F_FP_SHA=$(json_get "d['ffmpeg']['ffprobe_exe_sha256']")

for pin in "$W_EXE_SHA" "$F_FF_SHA" "$F_FP_SHA"; do
  grep -q "$pin" packages/os/auxiliary.blood \
    || { echo "pino $pin não compilado em packages/os/auxiliary.blood" >&2; exit 1; }
done
echo "ok cruzada: pinos Linux == pinos compilados"

mkdir -p "$OUT_DIR" "$WORK_DIR/cache"
CACHE="$WORK_DIR/cache"

get_pinned() { # nome url sha rotulo -> caminho
  path="$CACHE/$1"
  if [ ! -f "$path" ]; then echo "baixando $4 de $2" >&2; curl -fsSL -o "$path" "$2"; fi
  assert_sha "$path" "$3" "$4"
  echo "$path"
}

# --- waifu2x Linux (presente nas duas variantes) ---------------------------
W_ZIP=$(get_pinned "waifu2x-linux.zip" "$W_URL" "$W_ZIP_SHA" "waifu2x zip")
W_SRC="$WORK_DIR/waifu-src"; rm -rf "$W_SRC"; mkdir -p "$W_SRC"
unzip -oq "$W_ZIP" -d "$W_SRC"
W_ROOT=$(find "$W_SRC" -maxdepth 1 -mindepth 1 -type d | head -n 1)
assert_sha "$W_ROOT/waifu2x-ncnn-vulkan" "$W_EXE_SHA" "waifu2x linux exe"

# --- ffmpeg LGPL Linux (só a variante full) --------------------------------
F_TAR=$(get_pinned "ffmpeg-linux.tar.xz" "$F_URL" "$F_ZIP_SHA" "ffmpeg tar")
F_SRC="$WORK_DIR/ffmpeg-src"; rm -rf "$F_SRC"; mkdir -p "$F_SRC"
tar -xJf "$F_TAR" -C "$F_SRC"
F_ROOT=$(find "$F_SRC" -maxdepth 1 -mindepth 1 -type d | head -n 1)
assert_sha "$F_ROOT/bin/ffmpeg" "$F_FF_SHA" "ffmpeg linux exe"
assert_sha "$F_ROOT/bin/ffprobe" "$F_FP_SHA" "ffprobe linux exe"

# --- glibc exigida: maior GLIBC_* referenciada pelos binários do pacote ---
glibc_max() {
  local max=""
  for f in "$@"; do
    local m
    m=$({ objdump -T "$f" 2>/dev/null || readelf -V "$f" 2>/dev/null; } \
        | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -V | tail -n 1)
    if [ -n "$m" ]; then
      if [ -z "$max" ] || [ "$(printf '%s\n%s\n' "$max" "$m" | sort -V | tail -n 1)" = "$m" ]; then max=$m; fi
    fi
  done
  echo "${max:-2.27}"
}

WGPU_SHA=$(sha_of "$WGPU_LIB")
WGPU_TAG="v29.0.1.1"; WGPU_COMMIT="6aed50955d934ac36049ba8d002034841633ae02"
WGPU_LICENSE_DIR=""
for cand in "$(dirname "$WGPU_LIB")/.." "$(dirname "$WGPU_LIB")"; do
  if [ -f "$cand/LICENSE.MIT" ]; then WGPU_LICENSE_DIR=$cand; break; fi
done

# --- lançador (tar.gz e AppImage compartilham a conferência de glibc) -----
write_launcher() { # destino glibc_exigida modo(tar|appimage)
  local dest=$1 req=$2 mode=$3
  {
    echo '#!/bin/sh'
    echo '# Lançador do Mudae Crop: confere a glibc, aponta a libwgpu empacotada'
    echo '# (LD_LIBRARY_PATH precede o RUNPATH /usr/local/lib do binário) e a'
    echo '# pasta dos auxiliares (MUDAE_CROP_APP_DIR), e executa o binário real.'
    echo "MUDAE_GLIBC_REQUIRED=$req"
    cat <<'EOF'
_host_glibc() {
  ldd --version 2>/dev/null | sed -n 's/.*) \([0-9][0-9.]*\).*/\1/p' | head -n 1
}
_host=$( _host_glibc )
if [ -n "${_host:-}" ]; then
  _oldest=$(printf '%s\n%s\n' "$MUDAE_GLIBC_REQUIRED" "$_host" | sort -V | head -n 1)
  if [ "$_oldest" != "$MUDAE_GLIBC_REQUIRED" ]; then
    echo "mudae_crop: glibc $_host encontrada; este pacote exige glibc >= $MUDAE_GLIBC_REQUIRED. Atualize o sistema ou use um pacote mais antigo." >&2
    exit 127
  fi
fi
EOF
    if [ "$mode" = tar ]; then
      cat <<'EOF'
_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export LD_LIBRARY_PATH="$_dir/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export MUDAE_CROP_APP_DIR="$_dir/bin"
exec "$_dir/bin/mudae_crop.bin" "$@"
EOF
    else
      cat <<'EOF'
_here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export LD_LIBRARY_PATH="$_here/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export MUDAE_CROP_APP_DIR="$_here/usr/bin"
exec "$_here/usr/bin/mudae_crop.bin" "$@"
EOF
    fi
  } > "$dest"
  chmod +x "$dest"
}

# --- estágio de uma variante ----------------------------------------------
# $1 variante  $2 glibc exigida  $3 dir de saída do estágio
stage_variant() {
  local variant=$1 req=$2 stage=$3
  rm -rf "$stage"; mkdir -p "$stage/bin" "$stage/lib" "$stage/licenses"
  install -m 0755 "$EXE" "$stage/bin/mudae_crop.bin"
  install -m 0755 "$WGPU_LIB" "$stage/lib/libwgpu_native.so"
  install -m 0755 "$W_ROOT/waifu2x-ncnn-vulkan" "$stage/bin/waifu2x-ncnn-vulkan"
  cp -r "$W_ROOT"/models-* "$stage/bin/" 2>/dev/null || true
  install -m 0644 "$W_ROOT/LICENSE" "$stage/licenses/waifu2x-ncnn-vulkan-MIT.txt"
  install -m 0644 packaging/lbpcascade-animeface-MIT.txt "$stage/licenses/lbpcascade-animeface-MIT.txt"
  if [ -n "$WGPU_LICENSE_DIR" ]; then
    install -m 0644 "$WGPU_LICENSE_DIR/LICENSE.MIT" "$stage/licenses/wgpu-native-MIT.txt"
    install -m 0644 "$WGPU_LICENSE_DIR/LICENSE.APACHE" "$stage/licenses/wgpu-native-APACHE.txt"
  fi
  if [ "$variant" = full ]; then
    install -m 0755 "$F_ROOT/bin/ffmpeg" "$stage/bin/ffmpeg"
    install -m 0755 "$F_ROOT/bin/ffprobe" "$stage/bin/ffprobe"
    install -m 0644 "$F_ROOT/LICENSE.txt" "$stage/licenses/ffmpeg-LGPLv3.txt"
  fi
  write_launcher "$stage/mudae_crop" "$req" tar
  python3 - "$stage" "$variant" "$req" <<'PY'
import json, os, sys
stage, variant, req = sys.argv[1], sys.argv[2], sys.argv[3]
pins = json.load(open("packaging/auxiliaries-linux.json"))
w, f = pins["waifu2x"], pins["ffmpeg"]
ver = os.environ["VERSION"]; 
ff_section = (
    f"3) FFmpeg {f['version']} — presente SÓ na variante full\n"
    f"   Build LGPL linux64 (sem partes GPL), licença GNU LGPLv3.\n"
    f"   Texto completo em licenses/ffmpeg-LGPLv3.txt.\n"
    f"   Origem: {f['url']}\n"
    f"   SHA-256 de ffmpeg:  {f['ffmpeg_exe_sha256']}\n"
    f"   SHA-256 de ffprobe: {f['ffprobe_exe_sha256']}\n"
) if variant == "full" else (
    "3) FFmpeg — NÃO presente nesta variante\n"
    f"   Esta variante basic não traz ffmpeg/ffprobe: a origem de vídeo fica\n"
    f"   desligada (a variante full traz o build LGPL de {f['version']}).\n"
)
notices = f"""Mudae Crop {ver} (Linux, variante {variant}) — avisos de licença

Elementos do pacote e suas licenças:

1) Mudae Crop (este aplicativo)
   Código-fonte e histórico do projeto:
   https://github.com/PHSebastiao/mudae-crop
   O compilador Blood que o gerou é distribuído sob a licença MIT
   (https://github.com/anomalyco/blood); os avisos dele acompanham o
   artefato do compilador no repositório.

2) waifu2x-ncnn-vulkan {w['version']} (Linux) — presente nas duas variantes
   Licença MIT. Texto completo em licenses/waifu2x-ncnn-vulkan-MIT.txt.
   Origem: {w['url']}
   SHA-256 do executável: {w['exe_sha256']}

{ff_section}
4) wgpu-native v29.0.1.1 recompilado com a opção econômica (issue #69)
   Licenças MIT e Apache-2.0 (licenses/wgpu-native-MIT.txt e
   licenses/wgpu-native-APACHE.txt, quando incluídas).
   Fonte: https://github.com/gfx-rs/wgpu-native (commit
   6aed50955d934ac36049ba8d002034841633ae02), com a troca de uma linha
   em src/conv.rs descrita em packaging/build-wgpu-economical.sh:
   primeiros blocos de memória de GPU de 8 MiB, não 128 MiB.

5) Detector de rosto de anime (tabela lbpcascade_animeface, compilada no
   aplicativo) — Copyright (C) 2011 nagadomi@nurs.or.jp, licença MIT.
   Texto completo em packages/pixels/face_table.blood e em
   licenses/lbpcascade-animeface-MIT.txt.
   Origem: https://github.com/nagadomi/lbpcascade_animeface

Os SHA-256 acima são os pinos do empacotamento
(packaging/auxiliaries-linux.json) e os mesmos valores compilados no
aplicativo (packages/os/auxiliary.blood, constantes *_LINUX_SHA256):
em execução, o app confere o SHA-256 dos auxiliares empacotados antes
de rodá-los; um arquivo divergente não é executado.
"""
open(os.path.join(stage, "licenses/THIRD-PARTY-NOTICES.txt"), "w").write(notices)

spec_met = req == "2.27" or (tuple(map(int, req.split("."))) <= (2, 27))
info = {
    "product": "Mudae Crop",
    "version": ver,
    "variant": variant,
    "target": "x86_64-unknown-linux-gnu",
    "git_sha": os.environ.get("GIT_SHA", ""),
    "blood_version": os.environ.get("BLOOD_VERSION", ""),
    "blood_commit": os.environ.get("BLOOD_COMMIT", ""),
    "packaging_run": os.environ.get("RUN_ID", ""),
    "exe_sha256": os.environ["EXE_SHA"],
    "glibc_required": req,
    "glibc_spec_target": "2.27",
    "glibc_spec_met": spec_met,
    "wgpu": {
        "name": "wgpu-native", "tag": "v29.0.1.1",
        "source_commit": "6aed50955d934ac36049ba8d002034841633ae02",
        "patch": "src/conv.rs: memory_hints Default -> wgt::MemoryHints::MemoryUsage",
        "first_block_device_mib": 8, "first_block_cpu_mib": 4,
        "official_first_block_device_mib": 128,
        "lib_sha256": os.environ["WGPU_SHA"],
    },
    "auxiliaries": {
        "waifu2x": {"version": w["version"], "exe_sha256": w["exe_sha256"], "zip_sha256": w["zip_sha256"]},
        "ffmpeg": ({"version": f["version"], "ffmpeg_exe_sha256": f["ffmpeg_exe_sha256"],
                     "ffprobe_exe_sha256": f["ffprobe_exe_sha256"], "zip_sha256": f["zip_sha256"]}
                   if variant == "full" else None),
    },
}
open(os.path.join(stage, "BUILD-INFO.json"), "w").write(json.dumps(info, indent=2) + "\n")

ff_line = ("- bin/ffmpeg / bin/ffprobe — leitura de vídeo (build LGPL; ver licenses/)"
           if variant == "full" else
           "- sem ffmpeg: a origem de vídeo fica desligada (ver licenses/THIRD-PARTY-NOTICES.txt)")
readme = f"""Mudae Crop {ver} para Linux (variante {variant})

Conteúdo:
- mudae_crop — lançador (confere a glibc e aponta as bibliotecas empacotadas)
- bin/mudae_crop.bin — o aplicativo (x86-64 com AVX2)
- bin/waifu2x-ncnn-vulkan + modelos — ampliação com waifu2x na exportação
{ff_line}
- lib/libwgpu_native.so — wgpu econômico (8 MiB iniciais, não 128 MiB)
- licenses/ — avisos de licença de tudo que acompanha o executável
- BUILD-INFO.json — versão, commit, glibc exigida e pinos conferidos

Requisitos do sistema:
- glibc >= {req} (o lançador confere e avisa se faltar)
- driver Vulkan (Wayland ou X11) e bibliotecas de desktop comuns:
  libwayland-client, libxkbcommon, libxcb(-randr), libharfbuzz,
  libfontconfig, libfreetype e glib/gio — presentes em qualquer desktop
  Linux atual. O waifu2x empacotado também usa libstdc++/libgomp do sistema.

Atualizações: o aplicativo nunca baixa nem instala nada sozinho. Nas
Configurações há um botão manual de checagem que lê só a lista pública
de releases do projeto e, havendo versão nova, oferece abrir a página
da release no navegador. Quem instala é você, pela página.

O SHA-256 dos auxiliares empacotados é conferido pelo aplicativo antes
de executá-los (valores em licenses/THIRD-PARTY-NOTICES.txt).
"""
open(os.path.join(stage, "README.txt"), "w").write(readme)
PY
}

export VERSION GIT_SHA BLOOD_VERSION BLOOD_COMMIT RUN_ID
export EXE_SHA=$(sha_of "$EXE") WGPU_SHA

EPOCH=$(git log -1 --format=%ct 2>/dev/null || echo 0)
ARTIFACTS=()

for variant in basic full; do
  if [ "$variant" = full ]; then
    REQ=$(glibc_max "$EXE" "$WGPU_LIB" "$W_ROOT/waifu2x-ncnn-vulkan" "$F_ROOT/bin/ffmpeg" "$F_ROOT/bin/ffprobe")
  else
    REQ=$(glibc_max "$EXE" "$WGPU_LIB" "$W_ROOT/waifu2x-ncnn-vulkan")
  fi
  echo "==> variante $variant: glibc exigida $REQ"

  STAGE="$WORK_DIR/stage-$variant"
  stage_variant "$variant" "$REQ" "$STAGE"

  TOP="mudae_crop-$VERSION-linux-$variant"
  TAR_PATH="$OUT_DIR/$TOP.tar.gz"
  rm -rf "$WORK_DIR/tar-$variant"; mkdir -p "$WORK_DIR/tar-$variant"
  cp -r "$STAGE" "$WORK_DIR/tar-$variant/$TOP"
  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$EPOCH" \
      -czf "$TAR_PATH" -C "$WORK_DIR/tar-$variant" "$TOP"
  ARTIFACTS+=("$TAR_PATH"); echo "built $TAR_PATH"

  if [ "$SKIP_APPIMAGE" -eq 0 ]; then
    TOOL=${APPIMAGETOOL:-$(command -v appimagetool || true)}
    [ -n "$TOOL" ] || { echo "appimagetool não encontrado (use --appimagetool ou --skip-appimage)" >&2; exit 1; }
    APPDIR="$WORK_DIR/AppDir-$variant"; rm -rf "$APPDIR"
    mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" \
      "$APPDIR/usr/share/applications" "$APPDIR/usr/share/icons/hicolor/scalable/apps" \
      "$APPDIR/usr/share/mudae_crop/licenses"
    cp -r "$STAGE/bin/." "$APPDIR/usr/bin/"
    install -m 0755 "$WGPU_LIB" "$APPDIR/usr/lib/libwgpu_native.so"
    install -m 0644 packaging/mudae_crop.desktop "$APPDIR/usr/share/applications/mudae_crop.desktop"
    install -m 0644 packaging/mudae_crop.desktop "$APPDIR/mudae_crop.desktop"
    install -m 0644 packaging/mudae_crop.svg "$APPDIR/usr/share/icons/hicolor/scalable/apps/mudae_crop.svg"
    cp "$APPDIR/usr/share/icons/hicolor/scalable/apps/mudae_crop.svg" "$APPDIR/mudae_crop.svg"
    ln -sf mudae_crop.svg "$APPDIR/.DirIcon"
    install -m 0644 "$STAGE/BUILD-INFO.json" "$APPDIR/usr/share/mudae_crop/BUILD-INFO.json"
    install -m 0644 "$STAGE/README.txt" "$APPDIR/usr/share/mudae_crop/README.txt"
    cp -r "$STAGE/licenses/." "$APPDIR/usr/share/mudae_crop/licenses/"
    write_launcher "$APPDIR/AppRun" "$REQ" appimage
    AI_PATH="$OUT_DIR/$TOP.AppImage"
    ARCH=x86_64 "$TOOL" ${APPIMAGE_RUNTIME:+--runtime-file "$APPIMAGE_RUNTIME"} "$APPDIR" "$AI_PATH" >/dev/null
    chmod +x "$AI_PATH"
    ARTIFACTS+=("$AI_PATH"); echo "built $AI_PATH"
  fi
done

: > "$OUT_DIR/SHA256SUMS.txt"
for a in "${ARTIFACTS[@]}"; do
  echo "$(sha_of "$a")  $(basename "$a")" >> "$OUT_DIR/SHA256SUMS.txt"
done
echo "done: ${#ARTIFACTS[@]} artifacts in $OUT_DIR"
cat "$OUT_DIR/SHA256SUMS.txt"
