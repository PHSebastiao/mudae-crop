#Requires -Version 7.0
<#
.SYNOPSIS
    Builds blood.exe for Windows x86-64 from the LLVM IR emitted on Linux, checks
    the bootstrap fixed point, builds the sealed std-store, and smoke-tests a new
    Blood program on Windows.

.DESCRIPTION
    This is the Windows half of the G1 pipeline for issue #28. It expects:
      - IrDir: the directory emitted by toolchain/blood/linux-emit-ir.sh
        (MANIFEST.txt, bootstrap.ps1, NNNN-*.ll shards, native sources, blood0.res);
      - BloodSource: a checkout of anomalyco/blood at the pinned commit;
      - OutDir: where to place blood.exe + std-store + BUILD-INFO.json.

    Prerequisites on the Windows host (the workflow installs them):
      - LLVM 21.1.8 (clang.exe, lld-link.exe, LLVM-C.dll), provisioned under
        C:\blood-ci-tools\llvm-<version> if missing;
      - Visual Studio Build Tools with the C++ desktop workload and a Windows
        10/11 SDK (located with vswhere + Enter-VsDevShell);
      - PowerShell 7 (this script uses ForEach-Object -Parallel via bootstrap.ps1
        and PowerShell 7 semantics).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$IrDir,
    [Parameter(Mandatory = $true)][string]$BloodSource,
    [Parameter(Mandatory = $true)][string]$OutDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Step {
    param([Parameter(Mandatory = $true)][string]$Message)
    Write-Host ""
    Write-Host "==> $Message"
}

function Get-VersionsEnv {
    param([Parameter(Mandatory = $true)][string]$Path)
    $map = @{}
    foreach ($raw in [System.IO.File]::ReadAllLines($Path)) {
        $line = $raw.Trim()
        if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
        $eq = $line.IndexOf('=')
        if ($eq -lt 1) { throw "Invalid line in ${Path}: $raw" }
        $key = $line.Substring(0, $eq).Trim()
        $value = $line.Substring($eq + 1).Trim()
        $map[$key] = $value
    }
    return $map
}

function Assert-Pe32PlusX64 {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Label
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "${Label}: file not found: $Path"
    }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 0x40) { throw "${Label}: file too small ($($bytes.Length) bytes)" }
    if ($bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "${Label}: missing MZ header" }
    $peOff = [System.BitConverter]::ToInt32($bytes, 0x3C)
    if ($peOff -lt 0x40 -or ($peOff + 26) -gt $bytes.Length) {
        throw "${Label}: invalid PE header offset ($peOff)"
    }
    if ($bytes[$peOff] -ne 0x50 -or $bytes[$peOff + 1] -ne 0x45 -or
        $bytes[$peOff + 2] -ne 0x00 -or $bytes[$peOff + 3] -ne 0x00) {
        throw "${Label}: missing PE\0\0 signature"
    }
    $machine = [System.BitConverter]::ToUInt16($bytes, $peOff + 4)
    $magic = [System.BitConverter]::ToUInt16($bytes, $peOff + 24)
    if ($machine -ne 0x8664) {
        throw ("${Label}: PE machine is 0x{0:X4}, expected x86-64 0x8664" -f $machine)
    }
    if ($magic -ne 0x020B) {
        throw ("${Label}: optional header magic is 0x{0:X4}, expected PE32+ 0x020B" -f $magic)
    }
}

function Get-BloodVersion {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $raw = (& $Exe --version | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "${Label} --version failed (exit $LASTEXITCODE)" }
    return $raw
}

function Assert-BloodVersion {
    param(
        [Parameter(Mandatory = $true)][string]$VersionText,
        [Parameter(Mandatory = $true)][string]$Expected,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $pattern = '^blood ' + [regex]::Escape($Expected) + '(\s|$)'
    if ($VersionText -notmatch $pattern) {
        throw "${Label} reports '$VersionText', expected blood $Expected"
    }
}

$pin = Get-VersionsEnv -Path (Join-Path $PSScriptRoot 'versions.env')
foreach ($key in @('BLOOD_COMMIT', 'BLOOD_VERSION', 'BLOOD_SEED_TAG', 'BLOOD_LLVM_VERSION', 'BLOOD_LLVM_WIN_ARCHIVE')) {
    if (-not $pin.ContainsKey($key) -or [string]::IsNullOrWhiteSpace($pin[$key])) {
        throw "toolchain/blood/versions.env is missing $key"
    }
}
$bloodCommit = $pin['BLOOD_COMMIT']
$bloodVersion = $pin['BLOOD_VERSION']
$llvmVersion = $pin['BLOOD_LLVM_VERSION']
$llvmArchive = $pin['BLOOD_LLVM_WIN_ARCHIVE']

$tempRoot = if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    [System.IO.Path]::GetTempPath()
} else {
    $env:RUNNER_TEMP
}

$IrDir = (Resolve-Path -LiteralPath $IrDir).Path
$BloodSource = (Resolve-Path -LiteralPath $BloodSource).Path
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)

# ---------------------------------------------------------------------------
# 1. Validate the emitted IR and the pinned Blood source.
# ---------------------------------------------------------------------------
Write-Step "Validate emitted IR in $IrDir"
$manifestPath = Join-Path $IrDir 'MANIFEST.txt'
$bootstrapPath = Join-Path $IrDir 'bootstrap.ps1'
foreach ($required in @($manifestPath, $bootstrapPath)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "Missing emitted IR file: $required"
    }
}
$manifest = @(Get-Content -LiteralPath $manifestPath)
$targetLine = $manifest | Where-Object { $_ -like 'target: *' } | Select-Object -First 1
if (-not $targetLine -or $targetLine.Substring(8).Trim() -ne 'x86_64-pc-windows-msvc') {
    throw "MANIFEST.txt target is not x86_64-pc-windows-msvc"
}
$shards = @($manifest | Where-Object { $_ -match '^[0-9]{4}-[^ ]+\.ll [0-9]' })
if ($shards.Count -eq 0) { throw "MANIFEST.txt lists no .ll shards" }
$nativeSources = @($manifest | Where-Object { $_ -match '^native-src: ([^ ]+) [0-9]' })
$resPath = Join-Path $IrDir 'blood0.res'
if (-not (Test-Path -LiteralPath $resPath -PathType Leaf)) {
    throw "Missing emitted resource file: $resPath"
}
Write-Host "IR: $($shards.Count) LLVM shard(s), $($nativeSources.Count) native C source(s)"

Write-Step "Validate pinned Blood source in $BloodSource"
$versionFile = Join-Path $BloodSource 'compiler\ir\version.blood'
if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
    throw "Blood source is missing compiler\ir\version.blood: $BloodSource"
}
$headOutput = (& git -C $BloodSource rev-parse HEAD 2>$null | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $headOutput.Length -eq 0) {
    throw "BloodSource is not a git checkout: $BloodSource"
}
if ($headOutput -ne $bloodCommit) {
    throw "Blood source HEAD '$headOutput' does not match pinned commit '$bloodCommit'"
}
$versionSrc = Get-Content -LiteralPath $versionFile -Raw
$parts = foreach ($part in @('MAJOR', 'MINOR', 'PATCH')) {
    $matchesPart = [regex]::Matches($versionSrc, "(?m)^pub const BLOOD_VERSION_${part}: u16 = ([0-9]+)u16\s*$")
    if ($matchesPart.Count -ne 1) {
        throw "compiler/ir/version.blood must declare exactly one BLOOD_VERSION_$part"
    }
    $matchesPart[0].Groups[1].Value
}
$sourceVersion = $parts -join '.'
if ($sourceVersion -ne $bloodVersion) {
    throw "Pinned version $bloodVersion != Blood source version $sourceVersion"
}
Write-Host "Blood source: commit $bloodCommit, version $sourceVersion"

# ---------------------------------------------------------------------------
# 1b. Apply local Blood patches (issue #71; isolated from upstream/Linux).
#     Every *.patch in toolchain/blood/patches must apply cleanly to the pinned
#     commit; failure stops the build before anything is compiled.
# ---------------------------------------------------------------------------
Write-Step "Apply local Blood patches (issue #71)"
$patchesDir = Join-Path $PSScriptRoot 'patches'
$patchFiles = @(Get-ChildItem -LiteralPath $patchesDir -Filter '*.patch' -File | Sort-Object Name)
if ($patchFiles.Count -eq 0) {
    throw "No local Blood patches found in $patchesDir"
}
$appliedPatches = @()
foreach ($patchFile in $patchFiles) {
    $checkOut = (& git -C $BloodSource apply --check --whitespace=nowarn -- $patchFile.FullName 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "Patch $($patchFile.Name) does not apply cleanly to Blood source at $bloodCommit`: $checkOut"
    }
    $applyOut = (& git -C $BloodSource apply --whitespace=nowarn -- $patchFile.FullName 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "Patch $($patchFile.Name) failed to apply: $applyOut"
    }
    $patchSha = (Get-FileHash -LiteralPath $patchFile.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $appliedPatches += [ordered]@{
        file   = $patchFile.Name
        path   = "toolchain/blood/patches/$($patchFile.Name)"
        sha256 = $patchSha
    }
    Write-Host "Applied $($patchFile.Name) (sha256=$patchSha)"
}

# ---------------------------------------------------------------------------
# 2. Provision LLVM and activate the Visual Studio C++ toolchain.
# ---------------------------------------------------------------------------
Write-Step "Provision LLVM $llvmVersion"
$llvmBase = if ([string]::IsNullOrWhiteSpace($env:BLOOD_LLVM_ROOT)) {
    'C:\blood-ci-tools'
} else {
    $env:BLOOD_LLVM_ROOT
}
$llvmRoot = Join-Path $llvmBase "llvm-$llvmVersion"
$llvmBin = Join-Path $llvmRoot 'bin'
$clangExe = Join-Path $llvmBin 'clang.exe'
if (-not (Test-Path -LiteralPath $clangExe -PathType Leaf)) {
    New-Item -ItemType Directory -Force -Path $llvmRoot | Out-Null
    $archivePath = Join-Path $tempRoot $llvmArchive
    $url = "https://github.com/llvm/llvm-project/releases/download/llvmorg-$llvmVersion/$llvmArchive"
    Write-Host "Downloading $url"
    & curl.exe -fsSL --retry 3 --retry-delay 5 -o $archivePath $url
    if ($LASTEXITCODE -ne 0) { throw "Failed to download LLVM $llvmVersion (exit $LASTEXITCODE)" }
    & tar.exe -xf $archivePath --strip-components=1 -C $llvmRoot
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $archivePath (exit $LASTEXITCODE)" }
    Remove-Item -LiteralPath $archivePath -Force -ErrorAction SilentlyContinue
}
foreach ($required in @('clang.exe', 'lld-link.exe', 'LLVM-C.dll')) {
    $full = Join-Path $llvmBin $required
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "LLVM package is missing $full"
    }
}
$clangVersion = (& $clangExe --version | Select-Object -First 1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw "clang.exe --version failed (exit $LASTEXITCODE)" }
Write-Host "clang: $clangVersion"

Write-Step "Activate MSVC and Windows SDK (vswhere + Enter-VsDevShell amd64)"
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) {
    throw "vswhere.exe not found at $vswhere"
}
$vsPath = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($vsPath)) {
    throw "Visual Studio Build Tools with the C++ desktop workload were not found"
}
Import-Module (Join-Path $vsPath 'Common7\Tools\Microsoft.VisualStudio.DevShell.dll')
Enter-VsDevShell -VsInstallPath $vsPath -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
if ([string]::IsNullOrWhiteSpace($env:LIB) -or [string]::IsNullOrWhiteSpace($env:INCLUDE)) {
    throw "Enter-VsDevShell did not populate LIB/INCLUDE"
}
Write-Host "MSVC: $vsPath"

$env:PATH = "$llvmBin;$env:PATH"
$env:BLOOD_LLVM_DLL = Join-Path $llvmBin 'LLVM-C.dll'
$env:BLOOD_LIBLLVM = Join-Path $llvmBin 'LLVM-C.dll'
$env:BLOOD_WIN_DIRECT_LLD = '1'
$env:NO_COLOR = '1'
$env:BLOOD_CALLS = 'off'

# ---------------------------------------------------------------------------
# 3. Link blood0.exe (B0) from the emitted IR using the generated bootstrap.ps1.
# ---------------------------------------------------------------------------
Write-Step "Compile IR shards and link blood0.exe (bootstrap.ps1)"
$env:BLOOD_JOBS = [string][Environment]::ProcessorCount
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $bootstrapPath
if ($LASTEXITCODE -ne 0) { throw "bootstrap.ps1 failed (exit $LASTEXITCODE)" }
$b0 = Join-Path $IrDir 'blood0.exe'
Assert-Pe32PlusX64 -Path $b0 -Label 'blood0.exe'
$b0Version = Get-BloodVersion -Exe $b0 -Label 'blood0.exe'
Write-Host "B0: $b0Version"
Assert-BloodVersion -VersionText $b0Version -Expected $bloodVersion -Label 'blood0.exe'

# ---------------------------------------------------------------------------
# 4. Stage the minimal bootstrap workspace and run the self-hosting stages.
# ---------------------------------------------------------------------------
Write-Step "Stage minimal bootstrap workspace"
$bootWs = Join-Path $tempRoot 'blood-bootstrap-ws'
if (Test-Path -LiteralPath $bootWs) { Remove-Item -LiteralPath $bootWs -Recurse -Force }
New-Item -ItemType Directory -Force -Path $bootWs | Out-Null
Copy-Item -LiteralPath (Join-Path $BloodSource 'package.blood') -Destination (Join-Path $bootWs 'package.blood')

$membersFile = Join-Path $BloodSource 'tools\bootstrap-members.txt'
if (-not (Test-Path -LiteralPath $membersFile -PathType Leaf)) {
    throw "Missing tools/bootstrap-members.txt in Blood source"
}
$members = @()
foreach ($rawLine in [System.IO.File]::ReadAllLines($membersFile)) {
    $line = $rawLine.Trim()
    if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
    if ($line -notmatch '^[A-Za-z0-9._/-]+$' -or $line.StartsWith('/') -or $line.EndsWith('/') -or $line.Contains('..')) {
        throw "Invalid bootstrap member path: $line"
    }
    $members += $line
}
if ($members.Count -eq 0) { throw "tools/bootstrap-members.txt lists no members" }
foreach ($member in $members) {
    $rel = $member -replace '/', '\'
    $srcDir = Join-Path $BloodSource $rel
    if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) {
        throw "Missing bootstrap member directory: $srcDir"
    }
    $dstDir = Join-Path $bootWs $rel
    $parent = Split-Path -Path $dstDir -Parent
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Copy-Item -LiteralPath $srcDir -Destination $dstDir -Recurse
    if (-not (Test-Path -LiteralPath (Join-Path $dstDir 'package.blood') -PathType Leaf)) {
        throw "Staged member is missing package.blood: $dstDir"
    }
}
$workspaceDecl = 'Workspace { members: ["std", "compiler", "pkg/*"] }' + "`n"
[System.IO.File]::WriteAllText((Join-Path $bootWs 'workspace.blood'), $workspaceDecl, [System.Text.UTF8Encoding]::new($false))
Write-Host "Staged $($members.Count) members: $($members -join ', ')"

foreach ($name in @('BLOOD_DB', 'BLOOD_QUERY_V2', 'B2_QUERY_V2', 'BLOOD_STD_STORE', 'B2_STD_STORE', 'BLOOD_OBJ_CACHE', 'BLOOD_LTO', 'BLOOD_PGO_GENERATE', 'BLOOD_PGO_USE', 'LLVM_PROFILE_FILE')) {
    Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
}
$env:BLOOD_STD_STORE = '0'
$env:BLOOD_OBJ_CACHE = '0'
$env:NO_COLOR = '1'

$stagesRoot = Join-Path $tempRoot 'blood-bootstrap-stages'
if (Test-Path -LiteralPath $stagesRoot) { Remove-Item -LiteralPath $stagesRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stagesRoot | Out-Null
$stageSeconds = [ordered]@{}

function Invoke-BootstrapStage {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][string]$Compiler,
        [Parameter(Mandatory = $true)][string]$StoreDir,
        [Parameter(Mandatory = $true)][string]$OutExe
    )
    if (Test-Path -LiteralPath $StoreDir) { Remove-Item -LiteralPath $StoreDir -Recurse -Force }
    if (Test-Path -LiteralPath $OutExe) { Remove-Item -LiteralPath $OutExe -Force }
    $outParent = Split-Path -Path $OutExe -Parent
    New-Item -ItemType Directory -Force -Path $outParent | Out-Null
    Write-Host "Building $Label with $Compiler"
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Push-Location -LiteralPath $bootWs
    try {
        & $Compiler --db $StoreDir build blood.drive.main --target x86_64-pc-windows-msvc -o $OutExe
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    $sw.Stop()
    $seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $stageSeconds[$Label] = $seconds
    if ($code -ne 0) { throw "Bootstrap $Label failed (exit $code) after ${seconds}s" }
    if (-not (Test-Path -LiteralPath $OutExe -PathType Leaf)) {
        throw "Bootstrap $Label exited 0 without writing $OutExe"
    }
    Write-Host "Stage $Label finished in ${seconds}s"
}

Write-Step "Run fixed-point bootstrap stages (B0 -> B1 -> B2 -> B3)"
$b1 = Join-Path $stagesRoot 'stage1\blood.exe'
$b2 = Join-Path $stagesRoot 'stage2\blood.exe'
$b3 = Join-Path $stagesRoot 'stage3\blood.exe'
Invoke-BootstrapStage -Label 'stage1' -Compiler $b0 -StoreDir (Join-Path $stagesRoot 'store1') -OutExe $b1
Invoke-BootstrapStage -Label 'stage2' -Compiler $b1 -StoreDir (Join-Path $stagesRoot 'store2') -OutExe $b2

$b1Hash = (Get-FileHash -LiteralPath $b1 -Algorithm SHA256).Hash.ToLowerInvariant()
$b2Hash = (Get-FileHash -LiteralPath $b2 -Algorithm SHA256).Hash.ToLowerInvariant()
$b1Len = (Get-Item -LiteralPath $b1).Length
$b2Len = (Get-Item -LiteralPath $b2).Length
Write-Host "B1: $b1Len bytes, sha256=$b1Hash"
Write-Host "B2: $b2Len bytes, sha256=$b2Hash"

$b3Hash = $b2Hash
$b3Len = $b2Len
$stage3Skipped = $true
if ($b1Len -eq $b2Len -and $b1Hash -ceq $b2Hash) {
    Write-Host "Fixed point: B1 == B2 ($b2Hash); skipping stage 3"
    $final = $b2
    $fixedPoint = 'B1 == B2'
} else {
    Write-Host "B1 != B2; running stage 3 to verify B2 == B3"
    Invoke-BootstrapStage -Label 'stage3' -Compiler $b2 -StoreDir (Join-Path $stagesRoot 'store3') -OutExe $b3
    $b3Hash = (Get-FileHash -LiteralPath $b3 -Algorithm SHA256).Hash.ToLowerInvariant()
    $b3Len = (Get-Item -LiteralPath $b3).Length
    Write-Host "B3: $b3Len bytes, sha256=$b3Hash"
    if ($b3Len -le 0 -or $b2Len -ne $b3Len -or $b2Hash -cne $b3Hash) {
        throw "Fixed point failed: B2 ($b2Len B, $b2Hash) != B3 ($b3Len B, $b3Hash)"
    }
    $final = $b3
    $stage3Skipped = $false
    $fixedPoint = 'B2 == B3'
}
Assert-Pe32PlusX64 -Path $final -Label 'blood.exe'
$finalVersion = Get-BloodVersion -Exe $final -Label 'blood.exe'
Write-Host "blood.exe: $finalVersion"
Assert-BloodVersion -VersionText $finalVersion -Expected $bloodVersion -Label 'blood.exe'
$fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($final)
$wantPeVersion = "$bloodVersion.0"
if ($fvi.ProductName -ne 'Blood' -or $fvi.FileVersion -ne $wantPeVersion -or $fvi.ProductVersion -ne $wantPeVersion) {
    throw "PE FileVersionInfo mismatch: expected ProductName='Blood' FileVersion/ProductVersion='$wantPeVersion', got ProductName='$($fvi.ProductName)' FileVersion='$($fvi.FileVersion)' ProductVersion='$($fvi.ProductVersion)'"
}

# ---------------------------------------------------------------------------
# 5. Build the sealed std-store with the final compiler.
# ---------------------------------------------------------------------------
Write-Step "Build sealed std-store"
$stdStore = Join-Path $tempRoot 'blood-std-store'
if (Test-Path -LiteralPath $stdStore) { Remove-Item -LiteralPath $stdStore -Recurse -Force }
Push-Location -LiteralPath $bootWs
try {
    & $final build --std-store $stdStore
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($code -ne 0) { throw "blood build --std-store failed (exit $code)" }
if (-not (Test-Path -LiteralPath (Join-Path $stdStore 'sysroot.k2') -PathType Leaf)) {
    throw "Sealed std-store is missing sysroot.k2"
}
$leakedPdbs = @(Get-ChildItem -LiteralPath $stdStore -Recurse -Filter '*.pdb' -File -Force -ErrorAction SilentlyContinue)
if ($leakedPdbs.Count -gt 0) {
    throw "Sealed std-store leaked .pdb file(s): $(($leakedPdbs | ForEach-Object { $_.FullName }) -join ', ')"
}
Write-Host "std-store: $((Get-ChildItem -LiteralPath $stdStore -Recurse -File -Force).Count) files, $(Get-ChildItem -LiteralPath $stdStore -Recurse -File -Force | Measure-Object -Property Length -Sum | ForEach-Object { $_.Sum }) bytes"

# ---------------------------------------------------------------------------
# 6. Assemble the distribution and smoke-test it from a clean directory.
# ---------------------------------------------------------------------------
Write-Step "Assemble compiler distribution in $OutDir"
if (Test-Path -LiteralPath $OutDir) { Remove-Item -LiteralPath $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Copy-Item -LiteralPath $final -Destination (Join-Path $OutDir 'blood.exe')
Copy-Item -LiteralPath $stdStore -Destination (Join-Path $OutDir 'std-store') -Recurse
Get-ChildItem -LiteralPath (Join-Path $OutDir 'std-store') -Recurse -File -Force | ForEach-Object {
    if ($_.IsReadOnly) { $_.IsReadOnly = $false }
}
foreach ($doc in @('LICENSE', 'UNICODE-LICENSE.txt', 'THIRD-PARTY-NOTICES.md')) {
    $srcDoc = Join-Path $BloodSource $doc
    if (Test-Path -LiteralPath $srcDoc -PathType Leaf) {
        Copy-Item -LiteralPath $srcDoc -Destination (Join-Path $OutDir $doc)
    }
}

Write-Step "Smoke-test a new Blood program with the built compiler"
$smokeRoot = Join-Path $tempRoot 'blood-smoke'
if (Test-Path -LiteralPath $smokeRoot) { Remove-Item -LiteralPath $smokeRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $smokeRoot | Out-Null
$compilerCopy = Join-Path $smokeRoot 'compiler'
Copy-Item -LiteralPath $OutDir -Destination $compilerCopy -Recurse
$distBlood = Join-Path $compilerCopy 'blood.exe'

# Force std-store discovery beside blood.exe rather than env overrides from the build.
foreach ($name in @('BLOOD_STD_STORE', 'B2_STD_STORE', 'BLOOD_DB', 'B2_DB', 'BLOOD_QUERY_V2', 'B2_QUERY_V2')) {
    Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
}
$env:NO_COLOR = '1'

$testText = ''
$runOut = ''
$helloExeHash = ''
Push-Location -LiteralPath $smokeRoot
try {
    $distVersion = (& $distBlood --version | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw "copied blood.exe --version failed (exit $LASTEXITCODE)" }
    Assert-BloodVersion -VersionText $distVersion -Expected $bloodVersion -Label 'copied blood.exe'
    Write-Host "blood --version: $distVersion"

    & $distBlood new hello
    if ($LASTEXITCODE -ne 0) { throw "blood new hello failed (exit $LASTEXITCODE)" }
    $helloDir = Join-Path $smokeRoot 'hello'
    foreach ($file in @('package.blood', 'main.blood')) {
        if (-not (Test-Path -LiteralPath (Join-Path $helloDir $file) -PathType Leaf)) {
            throw "blood new hello did not create $file"
        }
    }

    Push-Location -LiteralPath $helloDir
    try {
        & $distBlood load .
        if ($LASTEXITCODE -ne 0) { throw "blood load . failed (exit $LASTEXITCODE)" }
        & $distBlood check
        if ($LASTEXITCODE -ne 0) { throw "blood check failed (exit $LASTEXITCODE)" }
        $testRaw = & $distBlood --json test
        $testCode = $LASTEXITCODE
        $testText = ($testRaw | Out-String).Trim()
        Write-Host "blood --json test: $testText"
        if ($testCode -ne 0) { throw "blood test failed (exit $testCode)" }
        $test = $testText | ConvertFrom-Json
        foreach ($prop in @('ok', 'executed', 'passed', 'failed')) {
            if ($null -eq $test.PSObject.Properties[$prop]) {
                throw "blood test JSON is missing '$prop': $testText"
            }
        }
        if ($test.ok -ne $true -or [int64]$test.executed -lt 1 -or [int64]$test.passed -lt 1 -or [int64]$test.failed -ne 0) {
            throw "blood test did not pass: $testText"
        }
        & $distBlood build hello.main -o hello.exe
        if ($LASTEXITCODE -ne 0) { throw "blood build hello.main failed (exit $LASTEXITCODE)" }
        $helloExe = Join-Path $helloDir 'hello.exe'
        Assert-Pe32PlusX64 -Path $helloExe -Label 'hello.exe'
        $runOut = (& $helloExe | Out-String).Trim()
        $runCode = $LASTEXITCODE
        if ($runCode -ne 0) { throw "hello.exe exited $runCode" }
        if ($runOut -notmatch 'hello from hello') {
            throw "hello.exe printed unexpected output: '$runOut'"
        }
        $helloExeHash = (Get-FileHash -LiteralPath $helloExe -Algorithm SHA256).Hash.ToLowerInvariant()
        Write-Host "hello.exe: $runOut (exit 0)"
    } finally {
        Pop-Location
    }
} finally {
    Pop-Location
}

# ---------------------------------------------------------------------------
# 7. Build receipt.
# ---------------------------------------------------------------------------
$exePath = Join-Path $OutDir 'blood.exe'
$exeInfo = Get-Item -LiteralPath $exePath
$exeHash = (Get-FileHash -LiteralPath $exePath -Algorithm SHA256).Hash.ToLowerInvariant()
$stdStoreFiles = @(Get-ChildItem -LiteralPath (Join-Path $OutDir 'std-store') -Recurse -File -Force)
$stdStoreBytes = ($stdStoreFiles | Measure-Object -Property Length -Sum).Sum

$receipt = [ordered]@{
    schema             = 'mudae-crop.blood-g1.v1'
    blood_version      = $bloodVersion
    blood_commit       = $bloodCommit
    seed_tag           = $pin['BLOOD_SEED_TAG']
    patches_applied    = @($appliedPatches)
    target             = 'x86_64-pc-windows-msvc'
    llvm_version       = $llvmVersion
    ir_shards          = $shards.Count
    native_sources     = $nativeSources.Count
    stages             = [ordered]@{
        b1_bytes       = $b1Len
        b1_sha256      = $b1Hash
        b2_bytes       = $b2Len
        b2_sha256      = $b2Hash
        b3_bytes       = $b3Len
        b3_sha256      = $b3Hash
        stage3_skipped = $stage3Skipped
        fixed_point    = $fixedPoint
        stage_seconds  = $stageSeconds
    }
    blood_exe_bytes    = $exeInfo.Length
    blood_exe_sha256   = $exeHash
    std_store_files    = $stdStoreFiles.Count
    std_store_bytes    = $stdStoreBytes
    smoke              = [ordered]@{
        program         = 'blood new hello'
        version         = $distVersion
        test_json       = $testText
        hello_exe_sha256 = $helloExeHash
        hello_exe_output = $runOut
        hello_exe_exit  = 0
    }
}
$receiptJson = $receipt | ConvertTo-Json -Depth 8
[System.IO.File]::WriteAllText((Join-Path $OutDir 'BUILD-INFO.json'), $receiptJson + "`n", [System.Text.UTF8Encoding]::new($false))

$summary = @(
    '## Blood G1 — compilador Windows',
    '',
    "- Versão: ``$bloodVersion``",
    "- Commit Blood: ``$bloodCommit``",
    "- Patches locais aplicados: $($appliedPatches.Count) (``toolchain/blood/patches/``)",
    "- ``blood.exe``: $($exeInfo.Length) bytes, SHA-256 ``$exeHash``",
    "- Fixed point: $fixedPoint",
    "- ``std-store``: $($stdStoreFiles.Count) arquivos, $stdStoreBytes bytes",
    "- Smoke ``blood new hello``: teste ok, ``hello.exe`` -> $runOut",
    ''
)
if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value ($summary -join "`n") -Encoding utf8
}
Write-Host ""
Write-Host "blood-g1: OK version=$bloodVersion commit=$bloodCommit blood_exe=$($exeInfo.Length)B sha256=$exeHash fixed_point=$fixedPoint"
Write-Host "blood-g1: artifact=$OutDir"
