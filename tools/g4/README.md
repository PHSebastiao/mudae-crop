# G4 — arquivos arrastados para a janela no Windows (issue #32)

Harness descartável do portão **G4** da spec: prova que um C pequeno nosso
recebe os caminhos de arquivos soltos na janela no Windows, vários de uma vez,
com espaços e acentos, e consegue avisar a janela do Blood.

## Arquivos

| Arquivo | Papel |
|---|---|
| `main.c` | Alvo de drop Win32 em C11 (`DragAcceptFiles` + `WM_DROPFILES`). Cria uma janela própria, acha o HWND da janela Blood (`BloodUiWindowClass`), extrai contagem e caminhos com `DragQueryFileW`, grava tudo em UTF-8 no stdout e no log e acorda a janela do Blood com `WM_APP + 1`. |
| `build-g4.ps1` | Compila `main.c` com `cl.exe` do MSVC x64 (`vcvars64.bat` do Build Tools/VS 2022) e compila o helper de automação `drag_source.cs` com o `csc.exe` do .NET Framework. |
| `drag_source.cs` | Só automação de teste: janela WinForms borderless/topmost que inicia um arraste OLE real (`DoDragDrop` + `DataFormats.FileDrop`/`CF_HDROP`) e injeta movimento e botão do mouse com `SendInput`, para o Shell/OLE entregar `WM_DROPFILES` ao alvo como num arraste de verdade. |
| `run-g4.ps1` | Orquestra o teste: cria as amostras com espaços/acentos, abre a janela Blood do G2 (`tools/g2`), sobe o alvo C, faz 5 arrastes reais (`.png`, `.gif`, `.mp4`, um por vez e vários de uma vez) e compara contagem e cada caminho caractere a caractere no log. |

## Escolha: janela Win32 própria para o alvo, achando a janela do Blood

O portão pede um C pequeno que **acha a janela**, **recebe os caminhos** e
**avisa o app**. Para esta prova descartável o C registra uma **janela Win32
própria** (`BloodG4DropTargetClass`, título `Blood G4 Drop Target`) com
`DragAcceptFiles`/`WM_DROPFILES`, e separadamente acha a janela do Blood do G2
(`FindWindowW(L"BloodUiWindowClass", L"Blood G2 Windows Harness")`), registra
`hwnd`, `pid`, retângulo e cliente, e a acorda a cada drop.

Por que não anexar o `WM_DROPFILES` direto na janela do Blood a partir deste C
isolado:

- `DragAcceptFiles`/`WM_DROPFILES` entrega a mensagem ao **WndProc da janela
  alvo**, no processo dono dela. A janela do Blood (`pkg/ui/win/shell_win.c`)
  não trata `WM_DROPFILES`; um C em outro processo não recebe a mensagem.
- `RegisterDragDrop`/`IDropTarget` exige que a janela pertença à thread que
  registra o alvo (mesmo processo/thread da UI).
- Por isso o teste isola a pergunta do portão ("o Windows entrega caminhos a um
  C nosso?") numa janela Win32 nossa, que é o mesmo tipo de janela que o Blood
  abre, e prova à parte que o C acha o HWND do Blood e o acorda.

O que o app final vai precisar (detalhes nas notas de integração abaixo): o C
fica ligado ao próprio executável Blood em `packages/os`, roda na thread da UI,
acha o HWND da janela do Blood (classe `BloodUiWindowClass`) e registra o alvo
**na própria janela do Blood** (de preferência `OLE IDropTarget`, que também dá
o destaque e a contagem ao passar por cima pedidos em O2).

## Como rodar

Pré-requisitos: Windows 10/11, PowerShell 7, Visual Studio/Build Tools C++ x64
(MSVC), `.NET Framework` (só para o `csc.exe` do helper de teste) e o harness
Blood do G2 já compilado (`tools/g2`, ex.: `C:\temp\blood-g2\g2.exe`).

```powershell
# compila o alvo C e o helper de automacao em C:\temp\blood-g4
pwsh -File tools/g4/build-g4.ps1 -OutExe 'C:\temp\blood-g4\g4drop.exe'

# roda os 5 casos (amostras com acentos e espacos em C:\temp\blood-g4\run)
pwsh -File tools/g4/run-g4.ps1 `
    -Exe 'C:\temp\blood-g4\g4drop.exe' `
    -DragSource 'C:\temp\blood-g4\drag_source.exe' `
    -BloodExe 'C:\temp\blood-g2\g2.exe' `
    -OutDir 'C:\temp\blood-g4\run'
```

O `build-g4.ps1` sem `-OutExe` grava em `%TEMP%\blood-g4`. O `run-g4.ps1` sai
`0` só com os 5 casos aprovados; cada linha `g4: case=N/5 PASS ...` traz
contagem, efeito OLE (`Copy`), comparação exata dos caminhos, aviso de wake e
confirmação do HWND do Blood.

## O que o C loga

Exemplo de um drop de 3 arquivos (linhas reais do log):

```text
g4: ready hwnd=0x440CEC accept_files=true
g4: blood_found hwnd=0x22914D6 pid=32992 rect=234,234,1050,873 client=800x600
g4: drop seq=4 count=3
g4: path seq=4 idx=0 value=C:\temp\blood-g4\run\amostras com ação ç\foto ção 1.png
g4: path seq=4 idx=1 value=C:\temp\blood-g4\run\amostras com ação ç\gif ação 2.gif
g4: path seq=4 idx=2 value=C:\temp\blood-g4\run\amostras com ação ç\vídeo coração 3.mp4
g4: notify seq=4 count=3 blood_hwnd=0x22914D6 wake=true
```

- `ready`: janela criada e `WS_EX_ACCEPTFILES` presente (`accept_files=true`).
- `blood_found`: HWND/pid/retângulo da janela Blood encontrada; o runner confere
  que é exatamente o HWND da janela do G2 que ele abriu.
- `drop`: contagem devolvida por `DragQueryFileW(hDrop, 0xFFFFFFFF, ...)`.
- `path`: cada caminho completo em UTF-8, na ordem entregue pelo Windows, com
  buffer alocado pelo tamanho devolvido por `DragQueryFileW` (sem limite de
  `MAX_PATH`).
- `notify`: aviso à janela do Blood (`PostMessageW(blood_hwnd, WM_APP + 1, 0, 0)`,
  o `WM_APP_WAKE` interno do shell do Blood) e `wake=true` se o `PostMessage`
  foi aceito.

## Resultados desta máquina

Máquina do G2: Windows 11 Pro 10.0.26300, RTX 5060, 1920×1080 a 96 DPI;
Blood 0.0.19 (commit `0154c82c`); `g2.exe` em `C:\temp\blood-g2\g2.exe`.

- **3 séries de 5 casos, 3/3 PASS** (`C:\temp\blood-g4\run`,
  `C:\temp\blood-g4\run2`, `C:\temp\blood-g4\run3`): 10 arquivos entregues por
  série, todos com caminho comparado por igualdade ordinal (inclusive `ç`, `ã`,
  `é`, espaços e pasta `amostras com ação ç`).
- Casos: 1 `.png`, 1 `.gif`, 1 `.mp4`, 3 de uma vez (`png+gif+mp4`), 4 de uma
  vez (`png+gif+mp4+png`). Todos retornaram `effect=Copy` no arraste OLE real,
  contagem exata, ordem/índices exatos e `notify wake=true` com o HWND do Blood.
- O arraste não foi um `PostMessage(WM_DROPFILES)` sintético: o `drag_source.exe`
  inicia `DoDragDrop` com `CF_HDROP` e injeta mouse real via `SendInput`
  (movimento + botão), então o Shell/OLE faz hit-test na janela sob o cursor e
  entrega `WM_DROPFILES` ao alvo, como no arraste do Explorer.
- Janela alvo: 800×600 (cliente 784×561); `WindowFromPoint` no centro confirmado
  igual ao HWND do alvo antes do arraste; `blood_found` igual ao HWND do G2.

Log da série final: `C:\temp\blood-g4\run\drop.log` (e `run2`, `run3`).

## Passo manual (conferência visual com o Explorer)

O teste automatizado cobre o caminho real OLE/Shell. Para conferir com o mouse
e o Explorer de uma pessoa:

1. `pwsh -File tools/g4/build-g4.ps1 -OutExe C:\temp\blood-g4\g4drop.exe`
2. Opcional, para o C achar a janela do Blood: abra `C:\temp\blood-g2\g2.exe`
   (a janela do G2 fica aberta até 20 s sem entrada; o alvo C continua de pé
   mesmo depois que ela fechar, só registra `blood_lost`).
3. `C:\temp\blood-g4\g4drop.exe --log C:\temp\blood-g4\manual.log --seconds 120`
   (use `--blood-title`/`--blood-class` se quiser apontar para outra janela;
   sem janela Blood ele funciona igual, com `wake=false`).
4. No Explorer, selecione um ou vários `.png`/`.gif`/`.mp4` (com espaços e
   acentos no nome e na pasta) e arraste até a janela **Blood G4 Drop Target**,
   soltando sobre ela.
5. A janela mostra `Drops recebidos: N` e o log/manual.log registra `drop`,
   cada `path` e `notify`.

## Notas para a integração futura (`packages/os`)

1. **Onde o C fica**: em `packages/os/native/` (por exemplo
   `filedrop_win.c`), ligado como o `native/mudae_crop_os.c` atual pelo bloco
   `ffi`/`common Link { c_sources: [...] }` do `package.blood`. Continua
   pequeno e isolado; a spec §14 restringe C a `mudae_crop.os`. O harness
   `tools/g4` é descartável e não vai para o app.
2. **Registro do alvo**: para o app, prefira **OLE `IDropTarget`** em vez de
   `DragAcceptFiles`: `DragEnter`/`DragOver`/`IDataObject::GetData(CF_HDROP)`
   dão a contagem antes de soltar (destaque violeta + contagem de O2) e `Drop`
   entrega o `HDROP`/`IDataObject` para extrair os caminhos; `DragLeave` limpa o
   destaque; devolver `DROPEFFECT_COPY`. Requer `OleInitialize` na thread da UI
   e `RegisterDragDrop(hwnd_blood, &drop_target)`. O laço do Blood
   (`poll_window` → `pump_win_messages` em `pkg/ui/win/shell_win.c`) bombeia
   todas as mensagens da fila da thread (`PeekMessageW(NULL, ...)` +
   `DispatchMessageW`), então o alvo OLE na mesma thread deve receber os
   retornos; **confirmar isso no ticket de arrastar da etapa 4**. Se
   `OleInitialize` conflitar com o modelo COM já usado pelo D3D12/DirectWrite,
   a reserva é `DragAcceptFiles(hwnd_blood, TRUE)` + subclasse do WndProc da
   janela do Blood (mesma thread/processo, repassando todas as outras
   mensagens) ou uma janela filha/auxiliar de drop; `RegisterDragDrop` e
   `DragAcceptFiles` não funcionam na janela do Blood a partir de outro
   processo/thread.
3. **Achar o HWND do Blood**: a classe é `BloodUiWindowClass` (criada em
   `pkg/ui/win/shell_win.c`). Nesta prova `FindWindowW(classe, título)` achou o
   HWND do G2 e bateu com o HWND do runner, com pid/retângulo/client
   disponíveis. No app final, como o C está no mesmo processo e roda na thread
   da UI, o mais robusto é o Blood passar o HWND (ou o C usar
   `EnumThreadWindows(GetCurrentThreadId(), ...)` filtrando a classe, ou
   `FindWindowW(L"BloodUiWindowClass", título do app)`), sem depender de título
   fixo de harness.
4. **Avisar o app**: `WM_APP + 1` (`WM_APP_WAKE`) só acorda o laço do shell; não
   carrega caminhos. No app final o C deve guardar os caminhos numa fila
   protegida (UTF-16 ou UTF-8) e chamar `blood_ui_post_event(host, EV_FILE_DROP,
   0, count, 0)` (o mesmo símbolo do Portão G2; `kind` fora da faixa reservada
   1..18, ex.: o 0x4720 do G2) usando o `host_handle` passado pelo Blood, ou
   expor uma função FFI de drenagem (`mudae_crop_os_filedrop_take`/`poll`) que
   o serviço `FileDrop` de `mudae_crop.os` chama ao receber o evento. O teste
   `fila manual` da spec §4 entra aí; `WM_APP_WAKE` sozinho não basta para
   entregar os caminhos.
5. **Extrair os caminhos**: `DragQueryFileW(hDrop, 0xFFFFFFFF, NULL, 0)` para a
   contagem; para cada item, pegar o tamanho com `DragQueryFileW(hDrop, i, NULL,
   0)` e alocar `len+1` (sem `MAX_PATH` fixo); converter com
   `WideCharToMultiByte(CP_UTF8, ...)` se o contrato do serviço for UTF-8;
   chamar `DragFinish(hDrop)` sempre, inclusive em erro; limitar contagem/
   tamanhos no estilo hostil da spec §14. O `main.c` já faz exatamente isso.
6. **Nível de integridade**: arrastar do Explorer não elevado para app elevado
   é bloqueado pelo UIPI do Windows; o app deve rodar não elevado (como o
   original e como esta prova). Se um dia precisar receber de outro nível,
   `ChangeWindowMessageFilterEx(..., WM_DROPFILES, MSGFLT_ALLOW, ...)` cobre
   `WM_DROPFILES`, mas OLE drag-drop entre níveis é restrito; documentar.
7. **Linux**: continua fora da v1; exigirá alteração no `pkg/ui` do Blood
   (spec §2/§13).

## Veredito do portão

**G4 PASSA.** O Windows entrega ao C pequeno os caminhos completos de `.png`,
`.gif` e `.mp4`, um e vários de uma vez, com espaços e acentos íntegros, e o C
acha o HWND da janela do Blood e a acorda. A alternativa "sai da v1" não é
acionada; arrastar e soltar no Windows permanece na v1.
