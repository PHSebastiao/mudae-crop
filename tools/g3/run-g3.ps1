#Requires -Version 7.0
<#
.SYNOPSIS
    Roda o harness do portao G3 (issue #31) para um tamanho/modo e resume cada execucao.

.DESCRIPTION
    Para cada execucao:
      - abre o g3.exe com `<Size> <Seconds> <Mode>`;
      - acompanha WorkingSet64/PrivateMemorySize64 do processo pelo sistema a cada 250 ms;
      - espera o processo sair e confere codigo de saida e log do harness;
      - guarda o log e o screenshot por execucao e imprime uma linha resumida com
        os percentis de envio, quadros por segundo e memoria.
    O harness se auto-verifica (auto-checagem vermelho->verde, 60 s, limiar de
    envio, quadros >= 59 fps, memoria estavel, fechamento limpo); este script so
    orquestra. O codigo de saida e 0 quando todas as execucoes terminaram com
    veredito valido (PASS ou FAIL do portao); 1 quando alguma execucao quebrou.
#>
[CmdletBinding()]
param(
    [string]$Exe = $(Join-Path $env:TEMP 'blood-g3\g3.exe'),
    [string]$Size = '450x700',
    [ValidateSet('image', 'external')]
    [string]$Mode = 'image',
    [int]$Seconds = 60,
    [int]$Runs = 1,
    [string]$OutDir = $(Join-Path $env:TEMP 'blood-g3\run'),
    [int]$ExitWaitMs = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Harness nao encontrado: $Exe (rode build-g3.ps1 antes)" }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
if ($ExitWaitMs -le 0) { $ExitWaitMs = ($Seconds + 30) * 1000 }

function Get-Fields {
    param([string]$Text, [string]$Needle)
    $line = ($Text -split "`r?`n" | Where-Object { $_ -like "*$Needle*" } | Select-Object -First 1)
    $h = @{}
    if (-not $line) { return $h }
    foreach ($tok in ($line -split '\s+')) {
        if ($tok -match '^([A-Za-z_][A-Za-z0-9_]*)=(.+)$') {
            $h[$Matches[1]] = $Matches[2]
        }
    }
    return $h
}

function Get-IntField {
    param([hashtable]$Fields, [string]$Key, [int64]$Default = -1)
    if ($Fields.ContainsKey($Key)) {
        $v = 0L
        if ([int64]::TryParse($Fields[$Key], [ref]$v)) { return $v }
    }
    return $Default
}

$failures = 0
$gatePasses = 0
for ($run = 1; $run -le $Runs; $run++) {
    $logPath = Join-Path $OutDir "g3-$Size-$Mode-run$run.log"
    $shotPath = Join-Path $OutDir "g3-$Size-$Mode-run$run.png"
    $workShot = Join-Path $OutDir 'g3-harness-window.png'
    Remove-Item -LiteralPath $logPath, $shotPath, $workShot -Force -ErrorAction SilentlyContinue

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.WorkingDirectory = $OutDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.ArgumentList.Add($Size)
    $psi.ArgumentList.Add([string]$Seconds)
    $psi.ArgumentList.Add($Mode)
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $wsSamples = [System.Collections.Generic.List[double]]::new()
    $privSamples = [System.Collections.Generic.List[double]]::new()
    $timedOut = $false
    while (-not $proc.HasExited) {
        if ($sw.ElapsedMilliseconds -ge $ExitWaitMs) {
            $timedOut = $true
            try { $proc.Kill($true) } catch { }
            break
        }
        try {
            $proc.Refresh()
            if (-not $proc.HasExited) {
                $wsSamples.Add([double]$proc.WorkingSet64)
                $privSamples.Add([double]$proc.PrivateMemorySize64)
            }
        } catch { }
        [void]$proc.WaitForExit(250)
    }
    if (-not $timedOut) { [void]$proc.WaitForExit(3000) }
    $exitCode = if ($timedOut) { -999 } elseif ($proc.HasExited) { $proc.ExitCode } else { -998 }
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $combined = $stdout + $stderr
    [System.IO.File]::WriteAllText($logPath, $combined, [System.Text.UTF8Encoding]::new($false))
    $proc.Dispose()

    if (Test-Path -LiteralPath $workShot -PathType Leaf) {
        Move-Item -LiteralPath $workShot -Destination $shotPath -Force
    }
    $shotBytes = if (Test-Path -LiteralPath $shotPath -PathType Leaf) { (Get-Item -LiteralPath $shotPath).Length } else { 0 }

    $cfg = Get-Fields $combined 'g3: config '
    $self = Get-Fields $combined 'selfcheck_ok='
    $upload = Get-Fields $combined 'g3: upload '
    $present = Get-Fields $combined 'g3: present '
    $other = Get-Fields $combined 'g3: other '
    $frames = Get-Fields $combined 'g3: frames '
    $rss = Get-Fields $combined 'rss_start='
    $heap = Get-Fields $combined 'heap_bytes_start='
    $resMatch = [regex]::Match($combined, 'g3: result (PASS|FAIL)')
    $result = if ($resMatch.Success) { $resMatch.Groups[1].Value } else { 'NONE' }
    $selfcheckOk = if ($self.ContainsKey('selfcheck_ok')) { $self['selfcheck_ok'] } else { 'missing' }
    $uploadCount = Get-IntField $upload 'count'
    $uploadFail = Get-IntField $upload 'fail'
    $uploadOver = Get-IntField $upload 'over'
    $uploadP50 = Get-IntField $upload 'p50_ns'
    $uploadP95 = Get-IntField $upload 'p95_ns'
    $uploadMax = Get-IntField $upload 'max_ns'
    $presentP50 = Get-IntField $present 'p50_ns'
    $presentP95 = Get-IntField $present 'p95_ns'
    $presentMax = Get-IntField $present 'max_ns'
    $stampMean = Get-IntField $other 'stamp_mean_ns'
    $stepMean = Get-IntField $other 'step_mean_ns'
    $framesPresented = Get-IntField $frames 'presented'
    $elapsedMs = Get-IntField $frames 'elapsed_ms'
    $fpsMilli = Get-IntField $frames 'fps_milli'
    $rssStart = Get-IntField $rss 'rss_start'
    $rssEnd = Get-IntField $rss 'rss_end'
    $rssMax = Get-IntField $rss 'rss_max'
    $rssQ1 = Get-IntField $rss 'rss_q1'
    $rssQ2 = Get-IntField $rss 'rss_q2'
    $rssQ3 = Get-IntField $rss 'rss_q3'
    $rssDelta = Get-IntField $rss 'delta'
    $rssSamples = Get-IntField $rss 'rss_samples'
    $heapDelta = Get-IntField $heap 'heap_bytes_delta'
    $heapAllocsDelta = Get-IntField $heap 'heap_allocs_delta'
    $targetUs = if ($cfg.ContainsKey('target_us')) { $cfg['target_us'] } else { '?' }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $wsFirstMb = if ($wsSamples.Count -gt 0) { [math]::Round($wsSamples[0] / 1MB, 1).ToString('0.0', $inv) } else { '-1' }
    $wsLastMb = if ($wsSamples.Count -gt 0) { [math]::Round($wsSamples[$wsSamples.Count - 1] / 1MB, 1).ToString('0.0', $inv) } else { '-1' }
    $wsMaxMb = if ($wsSamples.Count -gt 0) { [math]::Round(($wsSamples | Measure-Object -Maximum).Maximum / 1MB, 1).ToString('0.0', $inv) } else { '-1' }
    $privFirstMb = if ($privSamples.Count -gt 0) { [math]::Round($privSamples[0] / 1MB, 1).ToString('0.0', $inv) } else { '-1' }
    $privLastMb = if ($privSamples.Count -gt 0) { [math]::Round($privSamples[$privSamples.Count - 1] / 1MB, 1).ToString('0.0', $inv) } else { '-1' }
    $privMaxMb = if ($privSamples.Count -gt 0) { [math]::Round(($privSamples | Measure-Object -Maximum).Maximum / 1MB, 1).ToString('0.0', $inv) } else { '-1' }

    $harnessOk = ($exitCode -eq 0 -or $exitCode -eq 10) -and ($result -eq 'PASS' -or $result -eq 'FAIL') -and ($selfcheckOk -eq 'true') -and ($uploadCount -gt 0) -and (-not $timedOut)
    $gatePass = $harnessOk -and ($result -eq 'PASS') -and ($exitCode -eq 0)
    if ($gatePass) { $gatePasses += 1 }
    if (-not $harnessOk) { $failures += 1 }
    $state = if ($gatePass) { 'PASS' } elseif ($harnessOk) { 'FAIL' } else { 'ERROR' }

    Write-Host ("g3: run={0}/{1} {2} exit={3} size={4} mode={5} target_us={6} frames={7} elapsed_ms={8} fps_milli={9} upload_count={10} upload_fail={11} upload_over={12} upload_p50_ns={13} upload_p95_ns={14} upload_max_ns={15} present_p50_ns={16} present_p95_ns={17} present_max_ns={18} stamp_mean_ns={19} step_mean_ns={20} rss_start={21} rss_q1={22} rss_q2={23} rss_q3={24} rss_end={25} rss_delta={26} rss_max={27} rss_samples={28} heap_delta={29} heap_allocs_delta={30} os_ws_first_mb={31} os_ws_last_mb={32} os_ws_max_mb={33} os_priv_first_mb={34} os_priv_last_mb={35} os_priv_max_mb={36} screenshot_bytes={37} log={38}" -f `
        $run, $Runs, $state, $exitCode, $Size, $Mode, $targetUs, $framesPresented, $elapsedMs, $fpsMilli, $uploadCount, $uploadFail, $uploadOver, $uploadP50, $uploadP95, $uploadMax, $presentP50, $presentP95, $presentMax, $stampMean, $stepMean, $rssStart, $rssQ1, $rssQ2, $rssQ3, $rssEnd, $rssDelta, $rssMax, $rssSamples, $heapDelta, $heapAllocsDelta, $wsFirstMb, $wsLastMb, $wsMaxMb, $privFirstMb, $privLastMb, $privMaxMb, $shotBytes, $logPath)
    if ($timedOut) { Write-Host "g3: run=$run timed_out=true timeout_ms=$ExitWaitMs" }
}

if ($failures -gt 0) {
    Write-Host "g3: OVERALL ERROR failures=$failures runs=$Runs"
    exit 1
}
$verdict = if ($gatePasses -eq $Runs) { 'PASS' } else { 'FAIL' }
Write-Host "g3: OVERALL GATE $verdict passes=$gatePasses runs=$Runs"
exit 0
