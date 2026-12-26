#!/usr/bin/env bash
# Baixa o Blood preso em versions.env para <destino>, confere o SHA-256 do
# arquivo e a versão, e imprime a pasta do executável. No GitHub Actions
# também põe essa pasta no PATH e exporta BLOOD_VERSION e BLOOD_COMMIT.
# Roda no Linux e no Git Bash do Windows.
#
# Uso: bash toolchain/blood/install.sh <destino>
set -euo pipefail
dest=${1:?uso: install.sh <destino>}
here=$(cd "$(dirname "$0")" && pwd)
. "$here/versions.env"

case "$(uname -s)" in
    Linux) file="blood-$BLOOD_VERSION-linux-x86_64.tar.gz" want=$BLOOD_SHA256_LINUX_X86_64 ;;
    MINGW* | MSYS*) file="blood-$BLOOD_VERSION-windows-x86_64.zip" want=$BLOOD_SHA256_WINDOWS_X86_64 ;;
    *) echo "sistema sem suporte: $(uname -s)" >&2; exit 1 ;;
esac

mkdir -p "$dest"
dest=$(cd "$dest" && pwd)
curl -fsSL --retry 3 -o "$dest/$file" \
    "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/$file"
echo "$want  $dest/$file" | sha256sum -c - >&2

case "$file" in
    # O tar do Windows abre zip; o runner não tem unzip.
    *.zip) "$(cygpath "$SYSTEMROOT")/System32/tar.exe" -xf "$(cygpath -w "$dest/$file")" -C "$(cygpath -w "$dest")"; bin="$dest/bin"; exe="$bin/blood.exe" ;;
    *) tar -xzf "$dest/$file" -C "$dest"; bin="$dest"; exe="$bin/blood" ;;
esac
rm -f "$dest/$file"

# Fora do checkout e com o próprio binário: o workspace não decide a versão.
version=$(cd "$dest" && BLOOD_TOOLCHAIN=local "$exe" --version | head -n 1)
case "$version" in
    "blood $BLOOD_VERSION "* | "blood $BLOOD_VERSION") ;;
    *) echo "o binário diz '$version', esperado blood $BLOOD_VERSION" >&2; exit 1 ;;
esac
echo "$version" >&2

if [ "${GITHUB_ACTIONS:-}" = true ]; then
    command -v cygpath >/dev/null && bin=$(cygpath -w "$bin")
    echo "$bin" >> "$GITHUB_PATH"
    printf 'BLOOD_VERSION=%s\nBLOOD_COMMIT=%s\nBLOOD_TOOLCHAIN=local\n' "$BLOOD_VERSION" "$BLOOD_COMMIT" >> "$GITHUB_ENV"
fi
echo "$bin"
