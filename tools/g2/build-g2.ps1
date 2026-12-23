#Requires -Version 7.0
<#
.SYNOPSIS
    Compila o harness do portao G2 (issue #30) no checkout do Blood preso.

.DESCRIPTION
    Copia `tools/g2/main.blood` e `tools/g2/package.blood` para `pkg/g2/` do
    checkout do Blood e compila `g2.main` com o `blood.exe` do artefato G1,
    ativando o ambiente MSVC (vcvars via vswhere/DevShell) e o LLVM do host.
#>
[CmdletBinding()]
param(
    [string]$BloodSource = $(if ($env:BLOOD_SOURCE_DIR) { $env:BLOOD_SOURCE_DIR } else { 'C:\temp\blood-src' }),
    [string]$BloodCompiler = $(if ($env:BLOOD_EXE) { $env:BLOOD_EXE } else { 'C:\temp\blood-g2\compiler\blood.exe' }),
    [string]$OutDir = $(Join-Path $env:TEMP 'blood-g2'),
    [string]$OutExe = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$BloodSource = (Resolve-Path -LiteralPath $BloodSource).Path
$BloodCompiler = (Resolve-Path -LiteralPath $BloodCompiler).Path
if ([string]::IsNullOrWhiteSpace($OutExe)) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $OutDir = (Resolve-Path -LiteralPath $OutDir).Path
    $OutExe = Join-Path $OutDir 'g2.exe'
} else {
    $OutExe = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutExe)
    New-Item -ItemType Directory -Force -Path (Split-Path -Path $OutExe -Parent) | Out-Null
}

$versionFile = Join-Path $BloodSource 'compiler\ir\version.blood'
$uiPkg = Join-Path $BloodSource 'pkg\ui\package.blood'
foreach ($req in @($versionFile, $uiPkg)) {
    if (-not (Test-Path -LiteralPath $req -PathType Leaf)) {
        throw "BloodSource nao parece ser o checkout do Blood: faltou $req"
    }
}

$stageDir = Join-Path $BloodSource 'pkg\g2'
New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
foreach ($file in @('package.blood', 'main.blood')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $stageDir $file) -Force
}
Write-Host "g2: harness estagiado em $stageDir"

# Ambiente MSVC: se ja nao estiver ativo, localiza um vcvars64.bat (vswhere nesta
# maquina nao lista o Build Tools 2022) e importa o ambiente que ele imprime.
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
    Write-Host "g2: carregando ambiente MSVC de $vcvars"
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

$llvmCandidates = @(
    $(if ($env:BLOOD_LLVM_BIN) { $env:BLOOD_LLVM_BIN } else { $null }),
    'C:\blood-ci-tools\llvm-21.1.8\bin',
    'C:\Program Files\LLVM\bin'
) | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'clang.exe') -PathType Leaf) }
if (-not $llvmCandidates) { throw 'LLVM (clang.exe/lld-link.exe/LLVM-C.dll) nao encontrado' }
$llvmBin = @($llvmCandidates)[0]
$env:PATH = "$llvmBin;$env:PATH"
$env:BLOOD_WIN_DIRECT_LLD = '1'
foreach ($dll in @('LLVM-C.dll')) {
    $p = Join-Path $llvmBin $dll
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        $env:BLOOD_LLVM_DLL = $p
        $env:BLOOD_LIBLLVM = $p
        break
    }
}
$env:NO_COLOR = '1'
$env:BLOOD_CALLS = 'off'

Write-Host "g2: compilando g2.main -> $OutExe"
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Push-Location -LiteralPath $BloodSource
try {
    & $BloodCompiler build g2.main -o $OutExe
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
$sw.Stop()
if ($code -ne 0) { throw "blood build g2.main falhou (exit $code) apos $([math]::Round($sw.Elapsed.TotalSeconds,1))s" }
if (-not (Test-Path -LiteralPath $OutExe -PathType Leaf)) { throw "blood build g2.main nao escreveu $OutExe" }
$info = Get-Item -LiteralPath $OutExe
Write-Host "g2: OK exe=$OutExe bytes=$($info.Length) build_s=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
