# Atualização de verdade da 0.4.1: instala o app original, semeia os dados
# dele, roda o instalador novo e confere que o antigo saiu, que os dados
# antigos ficaram intactos e que o app novo os importa. Só para o runner do
# CI: mexe na instalação e nos dados do usuário corrente.
param([Parameter(Mandatory = $true)][string]$Setup)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'só roda no GitHub Actions' }

function Assert([bool]$Ok, [string]$What) { if (-not $Ok) { throw "falhou: $What" }; Write-Host "ok $What" }

$old = Join-Path $env:RUNNER_TEMP 'mudae-crop-0.4.1-setup.exe'
Invoke-WebRequest -UseBasicParsing -OutFile $old -Uri 'https://github.com/PHSebastiao/mudae-crop/releases/download/v0.4.1/Mudae-Crop-0.4.1-win64-setup.exe'
$sha = (Get-FileHash $old -Algorithm SHA256).Hash.ToLowerInvariant()
Assert ($sha -eq '4a139d8d080d49998dc5b6507363cab72a25ff24e6bf7905cb4fc81eef6e225a') 'instalador 0.4.1 é o publicado'
Start-Process $old -ArgumentList '/S' -Wait

$oldDir = Join-Path $env:LOCALAPPDATA 'mudae crop'
$newDir = Join-Path $env:LOCALAPPDATA 'Programs\Mudae Crop'
$oldKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\mudae crop'
Assert (Test-Path "$oldDir\mudae-crop.exe") '0.4.1 instalada'
Assert (Test-Path $oldKey) '0.4.1 registrada'

$settings = '{"token":"token-de-teste","defaultPrivacy":"secret","language":"ja","saveFolder":null,"borderColor":"#aabbcc","borderWidth":3,"exportFormat":"png","frameRatio":1,"tourSeen":true,"editorTourSeen":true}'
$history = '[{"kind":"export","title":"gato","format":"png","size":5,"createdAt":"2026-11-15T21:10:33.123Z","path":"C:\\x\\gato.png","fileName":"gato.png","width":450,"height":700}]'
Set-Content "$oldDir\settings.json" $settings -Encoding utf8NoBOM -NoNewline
Set-Content "$oldDir\history.json" $history -Encoding utf8NoBOM -NoNewline

# Os argumentos que o atualizador da 0.4.1 passa, mais /S (sem tela).
$p = Start-Process $Setup -ArgumentList '/S', '/P', '/R', '/UPDATE' -Wait -PassThru
Assert ($p.ExitCode -eq 0) 'instalador novo terminou bem'
Assert (Test-Path "$newDir\mudae_crop.exe") 'app novo instalado'
Assert (-not (Test-Path "$oldDir\mudae-crop.exe")) 'app antigo removido'
Assert (-not (Test-Path "$oldDir\uninstall.exe")) 'desinstalador antigo removido'
Assert (-not (Test-Path $oldKey)) 'registro antigo removido'
Assert ((Get-Content "$oldDir\settings.json" -Raw) -eq $settings) 'settings.json antigo intacto'
Assert ((Get-Content "$oldDir\history.json" -Raw) -eq $history) 'history.json antigo intacto'

$shell = New-Object -ComObject WScript.Shell
foreach ($folder in @([Environment]::GetFolderPath('Desktop'), (Join-Path ([Environment]::GetFolderPath('Programs')) 'Mudae Crop'))) {
    $lnk = Join-Path $folder 'Mudae Crop.lnk'
    Assert (Test-Path $lnk) "atalho $lnk"
    Assert ($shell.CreateShortcut($lnk).TargetPath -eq "$newDir\mudae_crop.exe") 'atalho aponta para o app novo'
}

# A importação roda antes de a janela abrir, então vale mesmo sem placa de vídeo.
$conf = Join-Path $env:USERPROFILE '.config\mudae-crop'
if (Test-Path $conf) { throw "$conf já existia" }
$savedHome = $env:HOME; $env:HOME = $null
$app = Start-Process "$newDir\mudae_crop.exe" -PassThru
$deadline = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $deadline -and -not (Test-Path "$conf\imagechest-token")) { Start-Sleep -Milliseconds 300 }
if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
$env:HOME = $savedHome
$new = Get-Content "$conf\settings.json" -Raw | ConvertFrom-Json
Assert ($new.language -eq 'ja' -and $new.defaultPrivacy -eq 'secret' -and $new.frameRatio -eq '1:1' -and $new.borderWidth -eq 3) 'preferências importadas'
Assert ((Get-Content "$conf\history.json" -Raw | ConvertFrom-Json).items[0].title -eq 'gato') 'histórico importado'
Assert (Test-Path "$conf\imagechest-token") 'token importado'
$blob = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes("$conf\imagechest-token"))
Assert (-not $blob.Contains('token-de-teste')) 'token guardado cifrado'
Assert (-not (Get-Content "$conf\settings.json" -Raw).Contains('token-de-teste')) 'token fora do settings.json novo'

$u = Start-Process "$newDir\uninstall.exe" -ArgumentList '/S' -Wait -PassThru
Assert ($u.ExitCode -eq 0) 'desinstalador novo terminou bem'
Start-Sleep -Seconds 2
Assert (-not (Test-Path $newDir)) 'app novo desinstalado'
Assert (-not (Test-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Mudae Crop.lnk'))) 'atalho removido'
Assert (Test-Path "$conf\settings.json") 'preferências sobrevivem à desinstalação'
Remove-Item $conf -Recurse -Force
