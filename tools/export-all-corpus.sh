#!/usr/bin/env bash
# Exportar todos (#58) sobre o corpus inteiro: monta uma pasta de entrada com
# as 12 imagens do bench/corpus (o MP4 vira o primeiro quadro via ffmpeg,
# porque o CLI não tem VideoTool), roda `export-all-corpus` do binário para
# uma pasta temporária e confere que saíram exatamente 12 PNGs — cada um já
# relido e decodificado pelo próprio CLI durante a exportação.
#
# Uso: tools/export-all-corpus.sh <binário> [pasta-do-corpus] [pasta-de-saída]
set -euo pipefail

bin=${1:?"uso: tools/export-all-corpus.sh <binário> [corpus] [saída]"}
root=$(cd "$(dirname "$0")/.." && pwd)
corpus=${2:-"$root/bench/corpus"}
out=${3:-}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
in_dir="$tmp/in"
out_dir=${out:-"$tmp/out"}
mkdir -p "$in_dir"

for f in "$corpus"/*.png "$corpus"/*.jpg "$corpus"/*.gif; do
  [ -e "$f" ] && cp "$f" "$in_dir/"
done
# O MP4 do corpus entra como o primeiro quadro (450x700, como no arquivo).
if [ -e "$corpus"/video-*.mp4 ]; then
  ffmpeg -hide_banner -loglevel error -y -i "$corpus"/video-*.mp4 -frames:v 1 \
    "$in_dir/video-450x700-30fps-2s.png"
fi

count_in=$(ls "$in_dir" | wc -l)
echo "export-all-corpus: $count_in imagens de entrada"

"$bin" export-all-corpus "$in_dir" "$out_dir"

count_out=$(ls "$out_dir"/*.png 2>/dev/null | wc -l)
echo "export-all-corpus: $count_out PNGs em $out_dir"
if [ "$count_out" -ne "$count_in" ]; then
  echo "export-all-corpus: esperado $count_in PNGs, saíram $count_out" >&2
  exit 1
fi
