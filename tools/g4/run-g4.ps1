#Requires -Version 7.0
<#
.SYNOPSIS
    Testa o portao G4 (issue #32): solta arquivos .png/.gif/.mp4, um e varios
    de uma vez, com espacos e acentos, sobre o alvo C e confere os caminhos.

.DESCRIPTION
    - cria as amostras em uma pasta com espacos e acentos;
    - abre a janela Blood do harness G2 (tools/g2) e confere que o C acha o
      HWND dela;
    - sobe o alvo C (tools/g4/main.c) e posiciona a janela;
    - para cada caso, usa drag_source.exe (OLE DoDragDrop + CF_HDROP + SendInput)
      para arrastar de verdade do ponto de origem ate o centro da janela alvo;
    - le o log UTF-8 do C e compara contagem e cada caminho caractere a
      caractere, e confere o aviso de wake para a janela do Blood.
#>
[CmdletBinding()]
param(
    [string]$Exe = (Join-Path $env:TEMP 'blood-g4\g4drop.exe'),
    [string]$DragSource = '',
    [string]$BloodExe = 'C:\temp\blood-g2\g2.exe',
    [string]$OutDir = (Join-Path $env:TEMP 'blood-g4\run')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

if ([string]::IsNullOrWhiteSpace($DragSource)) {
    $DragSource = Join-Path (Split-Path -Path $Exe -Parent) 'drag_source.exe'
}
if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Alvo C nao encontrado: $Exe (rode build-g4.ps1)" }
if (-not (Test-Path -LiteralPath $DragSource -PathType Leaf)) { throw "drag_source.exe nao encontrado: $DragSource (rode build-g4.ps1)" }
if (-not (Test-Path -LiteralPath $BloodExe -PathType Leaf)) { throw "Harness Blood (G2) nao encontrado: $BloodExe" }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
$DragSource = (Resolve-Path -LiteralPath $DragSource).Path
$BloodExe = (Resolve-Path -LiteralPath $BloodExe).Path

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

if (-not ('G4RunNative' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class G4RunNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr FindWindowW(string cls, string title);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool PostMessageW(IntPtr h, uint msg, UIntPtr wp, IntPtr lp);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")]
    public static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")]
    public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")]
    public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr h);
}
"@
}

$utf8 = [System.Text.UTF8Encoding]::new($false)
$logPath = Join-Path $OutDir 'drop.log'
$g2Out = Join-Path $OutDir 'g2.out'
$g2Err = Join-Path $OutDir 'g2.err'
Remove-Item -LiteralPath $logPath, $g2Out, $g2Err -Force -ErrorAction SilentlyContinue

function Read-LogText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    try {
        $fs = [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
        try {
            $sr = [System.IO.StreamReader]::new($fs, $utf8)
            return $sr.ReadToEnd()
        } finally {
            $fs.Dispose()
        }
    } catch {
        return ''
    }
}

function Wait-LogMatch {
    param([string]$Pattern, [int]$TimeoutMs = 5000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $text = Read-LogText -Path $logPath
        $m = [regex]::Match($text, $Pattern)
        if ($m.Success) { return $m }
        Start-Sleep -Milliseconds 30
    }
    return $null
}

function Wait-Window {
    param([string]$Class, [string]$Title, [int]$TimeoutMs = 10000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $h = [G4RunNative]::FindWindowW($Class, $Title)
        if ($h -ne [IntPtr]::Zero) { return $h }
        Start-Sleep -Milliseconds 30
    }
    return [IntPtr]::Zero
}

function Parse-HwndHex {
    param([string]$Hex)
    return [IntPtr]([Convert]::ToInt64($Hex, 16))
}

function Start-Quiet {
    param([string]$FilePath, [string]$Arguments, [string]$WorkingDirectory)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::new()
    $p.StartInfo = $psi
    [void]$p.Start()
    return [pscustomobject]@{
        Proc = $p
        OutTask = $p.StandardOutput.ReadToEndAsync()
        ErrTask = $p.StandardError.ReadToEndAsync()
    }
}

$bloodWrap = $null
$g4Wrap = $null
$blood = $null
$g4 = $null
$failures = 0
$casesPassed = 0
$totalPaths = 0

try {
    # Amostras com espacos e acentos no diretorio e no nome.
    $samplesDir = Join-Path $OutDir 'amostras com ação ç'
    New-Item -ItemType Directory -Force -Path $samplesDir | Out-Null
    $png = Join-Path $samplesDir 'foto ção 1.png'
    $gif = Join-Path $samplesDir 'gif ação 2.gif'
    $mp4 = Join-Path $samplesDir 'vídeo coração 3.mp4'
    $png2 = Join-Path $samplesDir 'fundo são 4.png'
    [System.IO.File]::WriteAllBytes($png, [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lGQ9WQAAAABJRU5ErkJggg=='))
    [System.IO.File]::WriteAllBytes($png2, [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgwJ/lGQ9WQAAAABJRU5ErkJggg=='))
    [System.IO.File]::WriteAllBytes($gif, [Convert]::FromBase64String('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='))
    [System.IO.File]::WriteAllBytes($mp4, [byte[]](0x00,0x00,0x00,0x18,0x66,0x74,0x79,0x70,0x69,0x73,0x6F,0x6D,0x00,0x00,0x02,0x00,0x69,0x73,0x6F,0x6D,0x6D,0x70,0x34,0x31))

    # Janela Blood do G2 (fica aberta ate o timeout de 20 s do harness ou ate ser fechada).
    $bloodWrap = Start-Quiet -FilePath $BloodExe -Arguments '' -WorkingDirectory $OutDir
    $blood = $bloodWrap.Proc
    $bloodHwnd = Wait-Window -Class 'BloodUiWindowClass' -Title 'Blood G2 Windows Harness' -TimeoutMs 12000
    if ($bloodHwnd -eq [IntPtr]::Zero) { throw 'janela do Blood (G2) nao apareceu' }
    Write-Host ("g4: blood_window hwnd=0x{0:X} pid={1}" -f $bloodHwnd.ToInt64(), $blood.Id)

    # Alvo C.
    $g4Args = "--log `"$logPath`" --title `"Blood G4 Drop Target`" --blood-title `"Blood G2 Windows Harness`" --seconds 60"
    $g4Wrap = Start-Quiet -FilePath $Exe -Arguments $g4Args -WorkingDirectory $OutDir
    $g4 = $g4Wrap.Proc
    $mReady = Wait-LogMatch -Pattern 'g4: ready hwnd=0x([0-9A-F]+) accept_files=(true|false)' -TimeoutMs 6000
    if (-not $mReady) { throw "alvo C nao ficou pronto; log=$(Read-LogText -Path $logPath)" }
    if ($mReady.Groups[2].Value -ne 'true') { throw 'DragAcceptFiles nao marcou WS_EX_ACCEPTFILES' }
    $mBlood = Wait-LogMatch -Pattern 'g4: blood_found hwnd=0x([0-9A-F]+) pid=(\d+)' -TimeoutMs 6000
    if (-not $mBlood) { throw "C nao achou a janela do Blood; log=$(Read-LogText -Path $logPath)" }
    $foundBlood = Parse-HwndHex $mBlood.Groups[1].Value
    if ($foundBlood -ne $bloodHwnd) {
        throw ("C achou HWND 0x{0:X} diferente do Blood 0x{1:X}" -f $foundBlood.ToInt64(), $bloodHwnd.ToInt64())
    }
    Write-Host ("g4: c_ready hwnd=0x{0:X} found_blood_hwnd=0x{1:X} match=true" -f (Parse-HwndHex $mReady.Groups[1].Value).ToInt64(), $foundBlood.ToInt64())

    $g4Hwnd = Wait-Window -Class 'BloodG4DropTargetClass' -Title 'Blood G4 Drop Target' -TimeoutMs 5000
    if ($g4Hwnd -eq [IntPtr]::Zero) { throw 'janela do alvo C nao encontrada' }
    if ([G4RunNative]::FindWindowW('BloodG4DropTargetClass', 'Blood G4 Drop Target') -ne $g4Hwnd) { throw 'HWND do alvo C inconsistente' }

    # Posiciona o alvo numa area livre e calcula o centro do cliente.
    $okPos = [G4RunNative]::SetWindowPos($g4Hwnd, [IntPtr](-1), 700, 300, 800, 600, 0x0040)
    if (-not $okPos) { throw 'SetWindowPos do alvo C falhou' }
    Start-Sleep -Milliseconds 250
    $rc = New-Object G4RunNative+RECT
    [void][G4RunNative]::GetClientRect($g4Hwnd, [ref]$rc)
    $pt = New-Object G4RunNative+POINT
    $pt.X = [int](($rc.Right - $rc.Left) / 2)
    $pt.Y = [int](($rc.Bottom - $rc.Top) / 2)
    [void][G4RunNative]::ClientToScreen($g4Hwnd, [ref]$pt)
    $under = [G4RunNative]::WindowFromPoint($pt)
    if ($under -ne $g4Hwnd) {
        throw ("centro do alvo 0x{0:X} esta coberto por 0x{1:X} em ({2},{3})" -f $g4Hwnd.ToInt64(), $under.ToInt64(), $pt.X, $pt.Y)
    }
    $srcX = 280
    $srcY = 220
    Write-Host ("g4: target hwnd=0x{0:X} client={1}x{2} center=({3},{4}) hit_test=true" -f $g4Hwnd.ToInt64(), ($rc.Right - $rc.Left), ($rc.Bottom - $rc.Top), $pt.X, $pt.Y)

    $cases = @(
        @{ Name = 'um png'; Files = @($png) },
        @{ Name = 'um gif'; Files = @($gif) },
        @{ Name = 'um mp4'; Files = @($mp4) },
        @{ Name = 'varios png+gif+mp4'; Files = @($png, $gif, $mp4) },
        @{ Name = 'varios 4 png+gif+mp4+png'; Files = @($png, $gif, $mp4, $png2) }
    )

    $seq = 0
    foreach ($case in $cases) {
        $seq += 1
        $files = @($case.Files)
        $dragOut = (& $DragSource $srcX $srcY $pt.X $pt.Y @files 2>&1 | Out-String).Trim()
        $dragExit = $LASTEXITCODE
        if ($dragExit -ne 0 -or $dragOut -notmatch '^effect=Copy$') {
            throw ("caso '{0}' falhou no arraste: exit={1} out={2}" -f $case.Name, $dragExit, $dragOut)
        }
        $mDrop = Wait-LogMatch -Pattern ("g4: drop seq={0} count=(\d+)" -f $seq) -TimeoutMs 5000
        if (-not $mDrop) {
            throw ("caso '{0}': drop seq={1} nao chegou ao C; log={2}" -f $case.Name, $seq, (Read-LogText -Path $logPath))
        }
        if ([int]$mDrop.Groups[1].Value -ne $files.Count) {
            throw ("caso '{0}': contagem {1} != {2}" -f $case.Name, $mDrop.Groups[1].Value, $files.Count)
        }
        $mNotify = Wait-LogMatch -Pattern ("g4: notify seq={0} count=(\d+) blood_hwnd=0x([0-9A-F]+) wake=(true|false)" -f $seq) -TimeoutMs 3000
        if (-not $mNotify) { throw ("caso '{0}': notify seq={1} nao apareceu" -f $case.Name, $seq) }
        $notifyHwnd = Parse-HwndHex $mNotify.Groups[2].Value
        $notifyWake = $mNotify.Groups[3].Value

        $logText = Read-LogText -Path $logPath
        $pathMatches = [regex]::Matches($logText, ("(?m)^g4: path seq={0} idx=(\d+) value=(.*)$" -f $seq))
        if ($pathMatches.Count -ne $files.Count) {
            throw ("caso '{0}': esperava {1} caminhos, recebeu {2}" -f $case.Name, $files.Count, $pathMatches.Count)
        }
        $received = @{}
        foreach ($pm in $pathMatches) {
            $received[[int]$pm.Groups[1].Value] = $pm.Groups[2].Value
        }
        $allOk = $true
        for ($i = 0; $i -lt $files.Count; $i++) {
            $expected = [System.IO.Path]::GetFullPath($files[$i])
            if (-not $received.ContainsKey($i)) { $allOk = $false; continue }
            if (-not [string]::Equals($received[$i], $expected, [System.StringComparison]::Ordinal)) {
                Write-Host ("g4: path_mismatch seq={0} idx={1} expected=[{2}] got=[{3}]" -f $seq, $i, $expected, $received[$i])
                $allOk = $false
            }
        }
        $notifyOk = ($notifyWake -eq 'true') -and ($notifyHwnd -eq $bloodHwnd)
        if (-not $allOk -or -not $notifyOk) {
            $failures += 1
            throw ("caso '{0}': paths_ok={1} notify_ok={2} (wake={3} hwnd=0x{4:X})" -f $case.Name, $allOk, $notifyOk, $notifyWake, $notifyHwnd.ToInt64())
        }
        $casesPassed += 1
        $totalPaths += $files.Count
        Write-Host ("g4: case={0}/{1} PASS name='{2}' count={3} effect=Copy paths_exact=true notify_wake=true blood_hwnd_match=true" -f $seq, $cases.Count, $case.Name, $files.Count)
        Start-Sleep -Milliseconds 120
    }
} catch {
    $failures += 1
    Write-Host ("g4: ERROR " + $_.Exception.Message)
} finally {
    if ($g4 -and -not $g4.HasExited) {
        $g4Hwnd = [G4RunNative]::FindWindowW('BloodG4DropTargetClass', 'Blood G4 Drop Target')
        if ($g4Hwnd -ne [IntPtr]::Zero) {
            [void][G4RunNative]::PostMessageW($g4Hwnd, 0x0010, [UIntPtr]::Zero, [IntPtr]::Zero) # WM_CLOSE
        }
        if (-not $g4.WaitForExit(4000)) {
            try { $g4.Kill($true) } catch { }
            [void]$g4.WaitForExit(2000)
        }
    }
    if ($g4) {
        $exitG4 = if ($g4.HasExited) { $g4.ExitCode } else { -999 }
        Write-Host "g4: c_exit=$exitG4 log=$logPath"
    }
    if ($blood -and -not $blood.HasExited) {
        try { $blood.Kill($true) } catch { }
        [void]$blood.WaitForExit(2000)
    }
    if ($g4Wrap) {
        try { [System.IO.File]::WriteAllText((Join-Path $OutDir 'g4.out'), $g4Wrap.OutTask.GetAwaiter().GetResult(), $utf8) } catch { }
        try { [System.IO.File]::WriteAllText((Join-Path $OutDir 'g4.err'), $g4Wrap.ErrTask.GetAwaiter().GetResult(), $utf8) } catch { }
    }
    if ($bloodWrap) {
        try { [System.IO.File]::WriteAllText($g2Out, $bloodWrap.OutTask.GetAwaiter().GetResult(), $utf8) } catch { }
        try { [System.IO.File]::WriteAllText($g2Err, $bloodWrap.ErrTask.GetAwaiter().GetResult(), $utf8) } catch { }
    }
    if ($failures -gt 0) {
        Write-Host ("g4: OVERALL FAIL failures={0} cases_passed={1}" -f $failures, $casesPassed)
        exit 1
    }
    Write-Host ("g4: OVERALL PASS cases={0} files_delivered={1}" -f $casesPassed, $totalPaths)
    exit 0
}
