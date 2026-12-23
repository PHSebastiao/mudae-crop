# G2 — interface do Blood no Windows (issue #30)

Harness descartável para o portão **G2** da spec: prova que o `pkg/ui` do Blood
(v0.0.19, commit `0154c82ca169f3809c1c4db43080b37073abb193`) abre uma janela
D3D12 no Windows, desenha e lê pixels de volta, aceita teclado e mouse, fecha
limpo e acorda quando uma tarefa em segundo plano chama `post_event`.

Baseado no exemplo `ui.smoke` (`pkg/ui/examples/smoke.blood`) do próprio Blood:
`ui.Window.open`, `ui.Scene.open`, `step_with`, `present_offscreen`/`present`,
`poll_window`, `route_event_with`, `read_pixels` e `screenshot`.

## Arquivos

| Arquivo | Papel |
|---|---|
| `main.blood` | Programa Blood do portão (`g2.main`). Auto-verifica e sai `0` só com tudo aprovado; grava o log em stderr e o screenshot `g2-harness-window.png` no diretório de trabalho. |
| `package.blood` | Manifesto do pacote `g2`, copiado pelo build para `pkg/g2/` no checkout do Blood. |
| `build-g2.ps1` | Copia o harness para `<BloodSource>/pkg/g2/` e compila com o `blood.exe` do artefato G1, carregando `vcvars64.bat` e o LLVM do host. |
| `run-g2.ps1` | Orquestra N execuções: acha a janela `Blood G2 Windows Harness` (`BloodUiWindowClass`), injeta mouse/teclado via `PostMessageW` no HWND (mesmo WndProc do input real), confere o código de saída e o log e copia log/PNG por execução. |

## Como rodar

Pré-requisitos: o artefato `blood-windows-x86_64` do G1 (o run verde
`51431263435`), um checkout do Blood no commit preso (ex.: `C:\temp\blood-src`),
Visual Studio C++ x64 e LLVM.

```powershell
# build (exemplo com os caminhos desta máquina)
pwsh -File tools/g2/build-g2.ps1 `
    -BloodSource 'C:\temp\blood-src' `
    -BloodCompiler 'C:\temp\blood-g2\compiler\blood.exe' `
    -OutExe 'C:\temp\blood-g2\g2.exe'

# 10 execuções seguidas, logs e PNGs em C:\temp\blood-g2\run
pwsh -File tools/g2/run-g2.ps1 -Exe 'C:\temp\blood-g2\g2.exe' -Runs 10 -OutDir 'C:\temp\blood-g2\run'
```

O runner sai `0` somente se todas as execuções passarem. Cada linha
`g2: run=N/M PASS ...` traz os números: quadros apresentados, `other_thread`,
`post_call_us`, `task_to_deliver_us`, `event_age_us`, contagem de eventos crus
(`raw_*`), mensagens de UI (`clicks`, `space`, `chara`), tempo de abertura,
tamanho do screenshot e caminho do log.

## O que o harness confere

- janela aberta (`Window.is_open`), tamanho de pixel e fonte DirectWrite
  (`Segoe UI`) medidas;
- quadro inicial desenhado em alvo offscreen, lido de volta em BGRA8
  (`read_pixels`) com a área azul do `clickzone` presente (> 1000 px), depois
  apresentado na janela;
- N ≥ 45 quadros apresentados a ~60 Hz (`poll_window(16)` + `invalidate`);
  prédio de apresentação (`present` retorna microssegundos do submit D3D12);
- tarefa em `std.tasks` (`PoolTasks`, `width=12`) rodando em thread diferente
  da UI: dorme 800 ms, chama `blood_ui_post_event` (o símbolo por trás de
  `Window.post_event`) com `kind=0x4720`, `a=1111`, `b=2222`;
- evento customizado recebido na inbox da UI com payload correto; latências
  medidas pelo relógio monotônico do host (QPC, o mesmo do `Clock.now` e do
  `ev.t_ns` carimbado no shell C);
- eventos crus de mouse/teclado (`EV_MOVE`, `EV_DOWN`, `EV_UP`, `EV_KEY`,
  `EV_TEXT`, `EV_FOCUS`) e mensagens de UI (`Msg.Click`, `Msg.Space`,
  `Msg.CharA`) contados;
- `Window.screenshot` grava PNG 800×600 (lê o alvo offscreen; o harness força
  um `present_offscreen` final antes de fotografar) e `Window.close` deixa
  `is_open == false`; saída `0` no sucesso e `10` em falha de verificação
  (`2` janela não abriu, `3` fonte).

O que fica para conferência manual: aparência visual da janela e sensação de
interação com mouse/teclado físico de uma pessoa; a injeção programática cobre
o caminho Win32 (`PostMessageW` → WndProc → inbox → `pkg/ui`), não o hardware.
