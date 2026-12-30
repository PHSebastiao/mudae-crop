# Empacotamento Windows do Mudae Crop (issue #68, spec §3 S5 / §13 / §14).
#
# Gera duas variantes — basic (com waifu2x, sem ffmpeg) e full (com
# waifu2x + ffmpeg LGPL) — cada uma como zip portátil e como instalador
# NSIS. Os auxiliares entram pinados por SHA-256
# (packaging/auxiliaries.json): o zip baixado é conferido contra o pino,
# os executáveis extraídos são conferidos de novo, e os mesmos valores
# são cruzados com os compilados em packages/os/auxiliary.blood — o
# empacotamento falha se os dois lugares divergirem.
#
# Uso (a partir da raiz do repo, com LF):
#   ./packaging/package-windows.ps1 -ExePath <mudae_crop.exe> `
#     -Version 1.1.0 -OutDir <dir> -WorkDir <dir> `
#     -BloodVersion <v> -BloodCommit <c> -GitSha <sha> -RunId <id>
param(
    [Parameter(Mandatory = $true)][string]$ExePath,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [string]$BloodVersion = "",
    [string]$BloodCommit = "",
    [string]$GitSha = "",
    [string]$RunId = "",
    [switch]$SkipInstaller
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

function Assert-Sha256([string]$Path, [string]$Expected, [string]$What) {
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $Expected.ToLowerInvariant()) {
        throw "$What SHA-256 mismatch: $actual != pinned $Expected ($Path)"
    }
    Write-Host "ok sha256 $What"
    return $actual
}

function Get-PinnedZip([string]$Name, [string]$Url, [string]$ExpectedSha, [string]$CacheDir) {
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $path = Join-Path $CacheDir "$Name.zip"
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Host "downloading $Name from $Url"
        Invoke-WebRequest -Uri $Url -OutFile $path -UseBasicParsing
    }
    Assert-Sha256 $path $ExpectedSha "$Name zip" | Out-Null
    return $path
}

# --- pinos e conferência cruzada com o código compilado -------------------
$pins = Get-Content -LiteralPath (Join-Path $repo 'packaging/auxiliaries.json') -Raw | ConvertFrom-Json
$w = $pins.waifu2x
$f = $pins.ffmpeg

# A versão do pacote tem de ser a do código: fonte única em main.blood.
$mainText = Get-Content -LiteralPath (Join-Path $repo 'packages/mudae_crop/main.blood') -Raw
if ($mainText -notmatch ('VERSION: str = "' + [regex]::Escape($Version) + '"')) {
    throw "Version $Version does not match VERSION in packages/mudae_crop/main.blood"
}

$auxBlood = Get-Content -LiteralPath (Join-Path $repo 'packages/os/auxiliary.blood') -Raw
foreach ($pair in @(
        @($w.exe_sha256, 'waifu2x exe'),
        @($f.ffmpeg_exe_sha256, 'ffmpeg exe'),
        @($f.ffprobe_exe_sha256, 'ffprobe exe'))) {
    if (-not $auxBlood.Contains($pair[0])) {
        throw "packaging pin for $($pair[1]) ($($pair[0])) not compiled in packages/os/auxiliary.blood"
    }
}
Write-Host "ok cross-check packaging pins == compiled pins"

New-Item -ItemType Directory -Force -Path $OutDir, $WorkDir | Out-Null
$cache = Join-Path $WorkDir 'cache'

# --- waifu2x (presente nas duas variantes) --------------------------------
$waifuZip = Get-PinnedZip 'waifu2x-ncnn-vulkan-20250915-windows' $w.url $w.zip_sha256 $cache
$waifuSrc = Join-Path $WorkDir 'waifu-src'
if (Test-Path -LiteralPath $waifuSrc) { Remove-Item -LiteralPath $waifuSrc -Recurse -Force }
Expand-Archive -LiteralPath $waifuZip -DestinationPath $waifuSrc -Force
$waifuRoot = Get-ChildItem -LiteralPath $waifuSrc -Directory | Select-Object -First 1
$waifuExe = Join-Path $waifuRoot.FullName $w.exe
Assert-Sha256 $waifuExe $w.exe_sha256 'waifu2x exe' | Out-Null

# --- ffmpeg LGPL (só a variante full) --------------------------------------
$ffZip = Get-PinnedZip 'ffmpeg-lgpl' $f.url $f.zip_sha256 $cache
$ffSrc = Join-Path $WorkDir 'ffmpeg-src'
if (Test-Path -LiteralPath $ffSrc) { Remove-Item -LiteralPath $ffSrc -Recurse -Force }
Expand-Archive -LiteralPath $ffZip -DestinationPath $ffSrc -Force
$ffRoot = Get-ChildItem -LiteralPath $ffSrc -Directory | Select-Object -First 1
$ffBin = Join-Path $ffRoot.FullName 'bin'
Assert-Sha256 (Join-Path $ffBin 'ffmpeg.exe') $f.ffmpeg_exe_sha256 'ffmpeg exe' | Out-Null
Assert-Sha256 (Join-Path $ffBin 'ffprobe.exe') $f.ffprobe_exe_sha256 'ffprobe exe' | Out-Null

# --- estágios ----------------------------------------------------------
function New-Stage([string]$Variant) {
    $stage = Join-Path $WorkDir "stage-$Variant"
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    Copy-Item -LiteralPath $ExePath -Destination (Join-Path $stage 'mudae_crop.exe')
    # O compilador gera subsistema de console, e o duplo clique abriria um
    # terminal junto da janela. No pacote o exe vira app de janela
    # (Subsystem 3 -> 2 no cabeçalho PE); a saída do CLI segue indo para
    # pipe ou arquivo.
    $exeOut = Join-Path $stage 'mudae_crop.exe'
    $pe = [System.IO.File]::ReadAllBytes($exeOut)
    $sub = [System.BitConverter]::ToInt32($pe, 60) + 24 + 68
    if ($pe[$sub] -ne 3 -or $pe[$sub + 1] -ne 0) { throw "unexpected PE subsystem in $exeOut" }
    $pe[$sub] = 2
    [System.IO.File]::WriteAllBytes($exeOut, $pe)
    Copy-Item -LiteralPath (Join-Path $repo 'packages/mudae_crop/mudae-crop.ico') -Destination $stage

    # waifu2x: executável, DLL do runtime OpenMP e as pastas de modelo no
    # layout original (o padrão do programa é -m models-cunet, relativo
    # à pasta de trabalho — ver a nota em packaging/README.md).
    Copy-Item -LiteralPath $waifuExe -Destination $stage
    $dlls = Get-ChildItem -LiteralPath $waifuRoot.FullName -File -Filter '*.dll'
    foreach ($dll in $dlls) { Copy-Item -LiteralPath $dll.FullName -Destination $stage }
    $models = Get-ChildItem -LiteralPath $waifuRoot.FullName -Directory -Filter 'models-*'
    foreach ($m in $models) { Copy-Item -LiteralPath $m.FullName -Destination $stage -Recurse }

    $licDir = Join-Path $stage 'licenses'
    New-Item -ItemType Directory -Force -Path $licDir | Out-Null
    Copy-Item -LiteralPath (Join-Path $waifuRoot.FullName 'LICENSE') `
        -Destination (Join-Path $licDir 'waifu2x-ncnn-vulkan-MIT.txt')

    if ($Variant -eq 'full') {
        Copy-Item -LiteralPath (Join-Path $ffBin 'ffmpeg.exe') -Destination $stage
        Copy-Item -LiteralPath (Join-Path $ffBin 'ffprobe.exe') -Destination $stage
        Copy-Item -LiteralPath (Join-Path $ffRoot.FullName 'LICENSE.txt') `
            -Destination (Join-Path $licDir 'ffmpeg-LGPLv3.txt')
    }

    $ffmpegSection = @"
3) FFmpeg $($f.version) — presente SÓ na variante full
   Build LGPL (sem partes GPL), licença GNU LGPLv3.
   Texto completo em licenses/ffmpeg-LGPLv3.txt.
   Origem: $($f.url)
   SHA-256 de ffmpeg.exe:  $($f.ffmpeg_exe_sha256)
   SHA-256 de ffprobe.exe: $($f.ffprobe_exe_sha256)
"@
    $ffmpegAbsentSection = @"
3) FFmpeg — NÃO presente nesta variante
   Esta variante basic não traz ffmpeg/ffprobe: a origem de vídeo fica
   desligada (a variante full traz o build LGPL de $($f.version), com o
   texto da licença em licenses/ffmpeg-LGPLv3.txt).
"@
    $notices = @"
Mudae Crop $Version (Windows, variante $Variant) — avisos de licença

Elementos do pacote e suas licenças:

1) Mudae Crop (este aplicativo)
   Código-fonte e histórico do projeto:
   https://github.com/PHSebastiao/mudae-crop
   O compilador Blood que o gerou é distribuído sob a licença MIT
   (https://github.com/anomalyco/blood); os avisos dele acompanham o
   artefato do compilador no repositório.

2) waifu2x-ncnn-vulkan $($w.version) — presente nas duas variantes
   Licença MIT. Texto completo em licenses/waifu2x-ncnn-vulkan-MIT.txt.
   Origem: $($w.url)
   SHA-256 do executável: $($w.exe_sha256)

$(if ($Variant -eq 'full') { $ffmpegSection } else { $ffmpegAbsentSection })

4) Detector de rosto de anime (tabela lbpcascade_animeface, compilada no
   aplicativo) — Copyright (C) 2011 nagadomi@nurs.or.jp, licença MIT.
   Texto completo em packages/pixels/face_table.blood e em
   licenses/lbpcascade-animeface-MIT.txt.
   Origem: https://github.com/nagadomi/lbpcascade_animeface

Os SHA-256 acima são os pinos do empacotamento (packaging/auxiliaries.json)
e os mesmos valores compilados no aplicativo (packages/os/auxiliary.blood):
em execução, o app confere o SHA-256 dos auxiliares empacotados antes de
rodá-los; um arquivo divergente não é executado.
"@
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'lbpcascade-animeface-MIT.txt') -Destination $licDir
    Set-Content -LiteralPath (Join-Path $licDir 'THIRD-PARTY-NOTICES.txt') -Value $notices -Encoding utf8

    $readme = @"
Mudae Crop $Version para Windows (variante $Variant)

Conteúdo:
- mudae_crop.exe — o aplicativo (requer x86-64 com AVX2; Windows 10 ou 11)
$(if ($Variant -eq 'full') { '- ffmpeg.exe / ffprobe.exe — leitura de vídeo (build LGPL; ver licenses/)' } else { '- sem ffmpeg: a origem de vídeo fica desligada (ver licenses/THIRD-PARTY-NOTICES.txt)' })
- waifu2x-ncnn-vulkan.exe + modelos — ampliação com waifu2x na exportação
- licenses/ — avisos de licença de tudo que acompanha o executável
- BUILD-INFO.json — versão, commit e pinos conferidos neste pacote

Atualizações: o aplicativo nunca baixa nem instala nada sozinho. Nas
Configurações há um botão manual de checagem que lê só a lista pública
de releases do projeto e, havendo versão nova, oferece abrir a página
da release no navegador. Quem instala é você, pela página.

O SHA-256 dos auxiliares empacotados é conferido pelo aplicativo antes
de executá-los (valores em licenses/THIRD-PARTY-NOTICES.txt).
"@
    Set-Content -LiteralPath (Join-Path $stage 'README.txt') -Value $readme -Encoding utf8

    $exeSha = (Get-FileHash -LiteralPath (Join-Path $stage 'mudae_crop.exe') -Algorithm SHA256).Hash.ToLowerInvariant()
    $info = [ordered]@{
        product        = 'Mudae Crop'
        version        = $Version
        variant        = $Variant
        target         = 'x86_64-pc-windows-msvc'
        git_sha        = $GitSha
        blood_version  = $BloodVersion
        blood_commit   = $BloodCommit
        packaging_run  = $RunId
        exe_sha256     = $exeSha
        auxiliaries    = [ordered]@{
            waifu2x    = [ordered]@{ version = $w.version; exe_sha256 = $w.exe_sha256; zip_sha256 = $w.zip_sha256 }
            ffmpeg     = $(if ($Variant -eq 'full') {
                             [ordered]@{ version = $f.version; ffmpeg_exe_sha256 = $f.ffmpeg_exe_sha256; ffprobe_exe_sha256 = $f.ffprobe_exe_sha256; zip_sha256 = $f.zip_sha256 }
                         } else { $null })
        }
    }
    ($info | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $stage 'BUILD-INFO.json') -Encoding utf8
    return $stage
}

# --- instalador NSIS ----------------------------------------------------
$makensis = $null
foreach ($cand in @('C:\Program Files (x86)\NSIS\makensis.exe', 'C:\Program Files\NSIS\makensis.exe')) {
    if (Test-Path -LiteralPath $cand) { $makensis = $cand; break }
}
if (-not $makensis) {
    $cmd = Get-Command makensis -ErrorAction SilentlyContinue
    if ($cmd) { $makensis = $cmd.Source }
}

$artifacts = @()
foreach ($variant in @('basic', 'full')) {
    $stage = New-Stage $variant
    $zipName = "mudae_crop-$Version-windows-$variant.zip"
    $zipPath = Join-Path $OutDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zipPath -CompressionLevel Optimal
    $artifacts += $zipPath
    Write-Host "built $zipPath"

    if (-not $SkipInstaller) {
        if (-not $makensis) { throw "makensis not found (instale o NSIS: choco install nsis)" }
        $setupName = "mudae_crop-$Version-windows-$variant-setup.exe"
        $setupPath = Join-Path $OutDir $setupName
        & $makensis /V2 /INPUTCHARSET UTF8 `
            "/DSTAGE_DIR=$stage" `
            "/DOUTFILE=$setupPath" `
            "/DVERSION=$Version" `
            "/DVARIANT=$variant" `
            (Join-Path $repo 'packaging/mudae-crop.nsi')
        if ($LASTEXITCODE -ne 0) { throw "makensis failed for $variant (exit $LASTEXITCODE)" }
        $artifacts += $setupPath
        Write-Host "built $setupPath"
    }
}

# SHA256SUMS dos artefatos finais.
$sums = foreach ($a in $artifacts) {
    $h = (Get-FileHash -LiteralPath $a -Algorithm SHA256).Hash.ToLowerInvariant()
    "$h  $(Split-Path -Leaf $a)"
}
# Em LF: com CRLF o `sha256sum -c` do Linux não acha os arquivos.
[System.IO.File]::WriteAllText((Join-Path $OutDir 'SHA256SUMS.txt'), (($sums -join "`n") + "`n"))
Write-Host "done: $($artifacts.Count) artifacts in $OutDir"
