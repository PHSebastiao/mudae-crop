#!/bin/sh
# Compila o wgpu-native "econômico" do pacote Linux (issue #69, spec §13).
#
# A documentação do Blood (pkg/ui/README.md, "Linux: use less GPU memory"
# no commit pinado) diz: os builds oficiais do wgpu-native v29 reservam
# blocos grandes de memória de GPU — começando em 128 MiB no dispositivo
# e 64 MiB visíveis à CPU — e a API C não muda isso. Para reservar menos,
# compila-se o wgpu-native do fonte trocando, em src/conv.rs, a linha
#   memory_hints: Default::default(),
# por
#   memory_hints: wgt::MemoryHints::MemoryUsage,
# e os primeiros blocos passam a 8 MiB (dispositivo) e 4 MiB (CPU).
#
# Este script faz exatamente isso, com o fonte preso (tag v29.0.1.1,
# commit abaixo — a .1.1, não a .0.0: medida no acer, a .0.0 não enxerga
# o adapter Vulkan Haswell (hasvk não-conforme) e a janela nem abre,
# enquanto a .1.1 enxerga; a troca de uma linha é a mesma nas duas),
# confere o commit e a presença da linha antes de
# trocar, e publica um prefixo:
#   <saída>/lib/libwgpu_native.so
#   <saída>/include/webgpu/{webgpu.h,wgpu.h}
#   <saída>/LICENSE.MIT, LICENSE.APACHE   (licenças do wgpu-native)
#   <saída>/WGPU-BUILD-INFO.txt           (commit, patch, SHA-256)
#
# Uso: packaging/build-wgpu-economical.sh <prefixo-de-saída>
# Requer: git, cargo (rustup; o rust-toolchain.toml do wgpu-native fixa
# o canal), clang/libclang para o bindgen do build.
set -eu

OUT=${1:?uso: build-wgpu-economical.sh <prefixo-de-saída>}
TAG=v29.0.1.1
COMMIT=6aed50955d934ac36049ba8d002034841633ae02
REPO=https://github.com/gfx-rs/wgpu-native

command -v cargo >/dev/null 2>&1 || { echo "cargo não encontrado no PATH" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/wgpu-economical.XXXXXX")
trap 'rm -rf "$WORK"' EXIT INT TERM
SRC="$WORK/wgpu-native"

echo "==> clonando $REPO@$TAG"
git clone --depth 1 --branch "$TAG" "$REPO" "$SRC"
git -C "$SRC" submodule update --init ffi/webgpu-headers

HEAD_SHA=$(git -C "$SRC" rev-parse HEAD)
[ "$HEAD_SHA" = "$COMMIT" ] || { echo "commit do fonte $HEAD_SHA != pinado $COMMIT" >&2; exit 1; }

grep -q 'memory_hints: Default::default(),' "$SRC/src/conv.rs" \
  || { echo "linha memory_hints esperada não encontrada em src/conv.rs" >&2; exit 1; }
sed -i 's/memory_hints: Default::default(),/memory_hints: wgt::MemoryHints::MemoryUsage,/' "$SRC/src/conv.rs"
grep -q 'memory_hints: wgt::MemoryHints::MemoryUsage,' "$SRC/src/conv.rs" \
  || { echo "patch não aplicado" >&2; exit 1; }
echo "==> patch econômico aplicado (MemoryHints::MemoryUsage)"

echo "==> cargo build --release -p wgpu-native"
(cd "$SRC" && cargo build --release -p wgpu-native)

mkdir -p "$OUT/lib" "$OUT/include/webgpu"
cp "$SRC/target/release/libwgpu_native.so" "$OUT/lib/libwgpu_native.so"
cp "$SRC/ffi/webgpu-headers/webgpu.h" "$OUT/include/webgpu/webgpu.h"
cp "$SRC/ffi/wgpu.h" "$OUT/include/webgpu/wgpu.h"
cp "$SRC/LICENSE.MIT" "$SRC/LICENSE.APACHE" "$OUT/"

LIB_SHA=$(sha256sum "$OUT/lib/libwgpu_native.so" | awk '{print $1}')
{
  echo "wgpu-native tag: $TAG"
  echo "wgpu-native source commit: $COMMIT"
  echo "patch: src/conv.rs memory_hints: Default::default() -> wgt::MemoryHints::MemoryUsage"
  echo "libwgpu_native.so sha256: $LIB_SHA"
  echo "cargo: $(cargo --version)"
} > "$OUT/WGPU-BUILD-INFO.txt"
echo "ok: $OUT/lib/libwgpu_native.so sha256=$LIB_SHA"
cat "$OUT/WGPU-BUILD-INFO.txt"
