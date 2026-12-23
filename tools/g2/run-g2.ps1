#Requires -Version 7.0
<#
.SYNOPSIS
    Roda o harness do portao G2 (issue #30) e injeta mouse/teclado via Win32.

.DESCRIPTION
    Para cada execucao:
      - abre o g2.exe e espera a janela "Blood G2 Windows Harness";
      - injeta WM_MOUSEMOVE/WM_LBUTTONDOWN/WM_LBUTTONUP, WM_KEYDOWN(VK_SPACE),
        WM_KEYUP e WM_CHAR('a') no HWND (mesmo WndProc do input real);
      - espera o processo sair e confere o codigo de saida e o log do harness;
      - guarda log e screenshot por execucao e imprime uma linha resumida.
    O harness se auto-verifica (frames, eventos de UI, tarefa/secondary thread,
    latencia do post_event, screenshot e fechamento); este script so orquestra.
#>
[CmdletBinding()]
param(
    [string]$Exe = $(Join-Path $env:TEMP 'blood-g2\g2.exe'),
    [int]$Runs = 1,
    [string]$OutDir = $(Join-Path $env:TEMP 'blood-g2\run'),
    [string]$Title = 'Blood G2 Windows Harness',
    [int]$AfterWindowMs = 150,
    [int]$WindowWaitMs = 10000,
    [int]$ExitWaitMs = 15000
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Harness nao encontrado: $Exe (rode build-g2.ps1 antes)" }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

if (-not ('G2Native' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class G2Native {
    [DllImport("user32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr FindWindowW(string className, string windowName);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool PostMessageW(IntPtr hWnd, uint msg, UIntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern uint GetDpiForWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr hWnd);
}
"@
}

$WM_MOUSEMOVE   = 0x0200u
$WM_LBUTTONDOWN = 0x0201u
$WM_LBUTTONUP   = 0x0202u
$WM_KEYDOWN     = 0x0100u
$WM_KEYUP       = 0x0101u
$WM_CHAR        = 0x0102u
$VK_SPACE       = 0x20u

function Send-G2Message {
    param(
        [Parameter(Mandatory = $true)][IntPtr]$Hwnd,
        [Parameter(Mandatory = $true)][uint32]$Msg,
        [Parameter(Mandatory = $true)][uint64]$WParam,
        [Parameter(Mandatory = $true)][int64]$LParam,
        [Parameter(Mandatory = $true)][string]$Label
    )
    if (-not [G2Native]::PostMessageW($Hwnd, $Msg, [UIntPtr]$WParam, [IntPtr]$LParam)) {
        throw "PostMessageW falhou em $Label (GetLastError=$([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
    }
}

function Invoke-G2Input {
    param([Parameter(Mandatory = $true)][IntPtr]$Hwnd)
    $dpi = [G2Native]::GetDpiForWindow($Hwnd)
    if ($dpi -lt 48u) { $dpi = 96u }
    $scale = [double]$dpi / 96.0
    # O rect "clickzone" fica no topo da coluna (pad 24 + titulo + estatisticas + gaps):
    # y logico ~110..230; x logico 24..776. (200,160) cai dentro em qualquer DPI.
    $x = [int][math]::Round(200.0 * $scale)
    $y = [int][math]::Round(160.0 * $scale)
    $lparam = [int64]((($y -band 0xFFFF) -shl 16) -bor ($x -band 0xFFFF))

    Send-G2Message -Hwnd $Hwnd -Msg $WM_MOUSEMOVE -WParam 0u -LParam $lparam -Label 'mouse move'
    Start-Sleep -Milliseconds 25
    Send-G2Message -Hwnd $Hwnd -Msg $WM_LBUTTONDOWN -WParam 1u -LParam $lparam -Label 'mouse down'
    Start-Sleep -Milliseconds 25
    Send-G2Message -Hwnd $Hwnd -Msg $WM_LBUTTONUP -WParam 0u -LParam $lparam -Label 'mouse up'
    Start-Sleep -Milliseconds 25
    Send-G2Message -Hwnd $Hwnd -Msg $WM_KEYDOWN -WParam $VK_SPACE -LParam 0x0000000000000001 -Label 'key space down'
    Start-Sleep -Milliseconds 25
    Send-G2Message -Hwnd $Hwnd -Msg $WM_KEYUP -WParam $VK_SPACE -LParam 0xC000000000000001 -Label 'key space up'
    Start-Sleep -Milliseconds 25
    Send-G2Message -Hwnd $Hwnd -Msg $WM_CHAR -WParam 97u -LParam 0x0000000000000001 -Label 'char a'
    return @{ dpi = $dpi; scale = $scale; x = $x; y = $y }
}

function Get-LogValue {
    param([string]$Text, [string]$Pattern)
    $m = [regex]::Match($Text, $Pattern)
    if (-not $m.Success) { return $null }
    return $m.Groups[1].Value
}

$failures = 0
for ($run = 1; $run -le $Runs; $run++) {
    $logPath = Join-Path $OutDir "g2-run$run.log"
    $shotPath = Join-Path $OutDir "g2-run$run.png"
    $workShot = Join-Path $OutDir 'g2-harness-window.png'
    Remove-Item -LiteralPath $logPath, $shotPath, $workShot -Force -ErrorAction SilentlyContinue

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.WorkingDirectory = $OutDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    $hwnd = [IntPtr]::Zero
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $WindowWaitMs) {
        $hwnd = [G2Native]::FindWindowW('BloodUiWindowClass', $Title)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        if ($proc.HasExited) { break }
        Start-Sleep -Milliseconds 30
    }
    $waitedMs = $sw.ElapsedMilliseconds
    $injected = $false
    $inputInfo = $null
    $injectError = ''
    if ($hwnd -ne [IntPtr]::Zero) {
        Start-Sleep -Milliseconds $AfterWindowMs
        try {
            $inputInfo = Invoke-G2Input -Hwnd $hwnd
            $injected = $true
        } catch {
            $injectError = $_.Exception.Message
        }
    } else {
        $injectError = 'janela nao encontrada'
    }

    $exited = $proc.WaitForExit($ExitWaitMs)
    if (-not $exited) {
        try { $proc.Kill($true) } catch { }
        [void]$proc.WaitForExit(3000)
    }
    $exitCode = if ($exited) { $proc.ExitCode } else { -999 }
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $combined = $stdout + $stderr
    [System.IO.File]::WriteAllText($logPath, $combined, [System.Text.UTF8Encoding]::new($false))
    $proc.Dispose()

    if (Test-Path -LiteralPath $workShot -PathType Leaf) {
        Move-Item -LiteralPath $workShot -Destination $shotPath -Force
    }
    $shotBytes = if (Test-Path -LiteralPath $shotPath -PathType Leaf) { (Get-Item -LiteralPath $shotPath).Length } else { 0 }

    $frames = Get-LogValue $combined 'frames presented=(\d+)'
    $other = Get-LogValue $combined 'other_thread=(true|false)'
    $postCallUs = Get-LogValue $combined 'post_call_us=(\d+)'
    $taskToDeliverUs = Get-LogValue $combined 'task_to_deliver_us=(\d+)'
    $eventAgeUs = Get-LogValue $combined 'event_age_us=(\d+)'
    $clicks = Get-LogValue $combined 'ui clicks=(\d+)'
    $space = Get-LogValue $combined 'ui clicks=\d+ space=(\d+)'
    $chara = Get-LogValue $combined 'ui clicks=\d+ space=\d+ chara=(\d+)'
    $rawKey = Get-LogValue $combined 'raw key=(\d+)'
    $rawText = Get-LogValue $combined 'raw key=\d+ text=(\d+)'
    $rawMove = Get-LogValue $combined 'raw key=\d+ text=\d+ move=(\d+)'
    $rawDown = Get-LogValue $combined 'raw key=\d+ text=\d+ move=\d+ down=(\d+)'
    $rawUp = Get-LogValue $combined 'raw key=\d+ text=\d+ move=\d+ down=\d+ up=(\d+)'
    $openMs = Get-LogValue $combined 'window opened=true open_elapsed_ms=(\d+)'
    $px = Get-LogValue $combined 'pixel_size=(\d+x\d+)'
    $result = Get-LogValue $combined 'result (PASS|FAIL)'

    $ok = ($result -eq 'PASS') -and ($exitCode -eq 0) -and ($shotBytes -gt 0) -and $injected -and ($other -eq 'true')
    if (-not $ok) { $failures += 1 }
    $state = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host ("g2: run={0}/{1} {2} exit={3} frames={4} other_thread={5} post_call_us={6} task_to_deliver_us={7} event_age_us={8} clicks={9} space={10} chara={11} raw_key={12} raw_text={13} raw_move={14} raw_down={15} raw_up={16} open_ms={17} px={18} screenshot_bytes={19} window_wait_ms={20} injected={21} log={22}" -f `
        $run, $Runs, $state, $exitCode, $frames, $other, $postCallUs, $taskToDeliverUs, $eventAgeUs, $clicks, $space, $chara, $rawKey, $rawText, $rawMove, $rawDown, $rawUp, $openMs, $px, $shotBytes, $waitedMs, $injected, $logPath)
    if (-not $injected) { Write-Host "g2: run=$run injection_error=$injectError" }
    if ($inputInfo) { Write-Host "g2: run=$run injected dpi=$($inputInfo.dpi) scale=$($inputInfo.scale) client_px=($($inputInfo.x),$($inputInfo.y))" }
}

if ($failures -gt 0) {
    Write-Host "g2: OVERALL FAIL failures=$failures runs=$Runs"
    exit 1
}
Write-Host "g2: OVERALL PASS runs=$Runs"
exit 0
