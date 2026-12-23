#Requires -Version 7.0
<#
.SYNOPSIS
    Compila o alvo de drop do portao G4 (issue #32) com o MSVC x64.

.DESCRIPTION
    Usa o vcvars64.bat do Visual Studio/Build Tools 2022 (ou 18) e compila
    `tools/g4/main.c` com cl.exe em `-OutExe` (padrao: %TEMP%\blood-g4\g4drop.exe).
    Nao depende do compilador Blood: o G4 so precisa do C do Windows.
#>
[CmdletBinding()]
param(
    [string]$OutDir = $(Join-Path $env:TEMP 'blood-g4'),
    [string]$OutExe = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($OutExe)) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $OutDir = (Resolve-Path -LiteralPath $OutDir).Path
    $OutExe = Join-Path $OutDir 'g4drop.exe'
} else {
    $OutExe = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutExe)
    New-Item -ItemType Directory -Force -Path (Split-Path -Path $OutExe -Parent) | Out-Null
    $OutDir = Split-Path -Path $OutExe -Parent
}

$source = Join-Path $PSScriptRoot 'main.c'
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Fonte nao encontrada: $source" }

if ([string]::IsNullOrWhiteSpace($env:LIB) -or [string]::IsNullOrWhiteSpace($env:INCLUDE)) {
    $vcvarsCandidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat')
    )
    foreach ($pattern in @(
        'C:\Program Files\Microsoft Visual Studio\2022\*\VC\Auxiliary\Build\vcvars64.bat',
        'C:\Program Files\Microsoft Visual Studio\18\*\VC\Auxiliary\Build\vcvars64.bat',
        'C:\Program Files (x86)\Microsoft Visual Studio\18\*\VC\Auxiliary\Build\vcvars64.bat'
    )) {
        $found = @(Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        $vcvarsCandidates += $found
    }
    $vcvars = $vcvarsCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $vcvars) { throw 'vcvars64.bat do Visual Studio C++ x64 nao encontrado (e LIB/INCLUDE nao estao ativos)' }
    Write-Host "g4: carregando ambiente MSVC de $vcvars"
    $envLines = & cmd.exe /d /s /c "`"`"$vcvars`" >nul && set`""
    if ($LASTEXITCODE -ne 0) { throw "vcvars64.bat falhou (exit $LASTEXITCODE)" }
    foreach ($line in $envLines) {
        if ($line -match '^([^=]+)=(.*)$') {
            [System.Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        }
    }
}
if ([string]::IsNullOrWhiteSpace($env:LIB) -or [string]::IsNullOrWhiteSpace($env:INCLUDE)) {
    throw 'ambiente MSVC nao preencheu LIB/INCLUDE'
}

Push-Location -LiteralPath $OutDir
try {
    Write-Host "g4: compilando $source -> $OutExe"
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & cl.exe /nologo /std:c11 /utf-8 /W4 /WX /O2 /DUNICODE /D_UNICODE /Fe:"$OutExe" "$source" /link user32.lib shell32.lib gdi32.lib
    $code = $LASTEXITCODE
    $sw.Stop()
    if ($code -ne 0) { throw "cl.exe falhou (exit $code)" }
} finally {
    Pop-Location
}
if (-not (Test-Path -LiteralPath $OutExe -PathType Leaf)) { throw "cl.exe nao escreveu $OutExe" }
$info = Get-Item -LiteralPath $OutExe
Write-Host "g4: OK exe=$OutExe bytes=$($info.Length) build_s=$([math]::Round($sw.Elapsed.TotalSeconds,1))"

# Helper de automacao (so para o teste): fonte de arraste OLE/WinForms.
if (-not [string]::IsNullOrWhiteSpace($OutExe)) {
    $dragCs = Join-Path $PSScriptRoot 'drag_source.cs'
    $dragExe = Join-Path (Split-Path -Path $OutExe -Parent) 'drag_source.exe'
    $cscCandidates = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    $csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if ($csc -and (Test-Path -LiteralPath $dragCs -PathType Leaf)) {
        & $csc '-nologo' "-out:$dragExe" '-r:System.Windows.Forms.dll' '-r:System.Drawing.dll' $dragCs
        if ($LASTEXITCODE -ne 0) { throw "csc.exe falhou ao compilar drag_source.cs (exit $LASTEXITCODE)" }
        $dragInfo = Get-Item -LiteralPath $dragExe
        Write-Host "g4: OK helper=$dragExe bytes=$($dragInfo.Length)"
    } else {
        Write-Host 'g4: aviso: csc.exe (.NET Framework) nao encontrado; drag_source.exe nao foi compilado'
    }
}
