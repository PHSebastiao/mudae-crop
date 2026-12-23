# G3 — trocar textura a cada quadro no Windows (issue #31)

Harness descartável para o portão **G3** da spec: mede o custo de criar/enviar uma
textura nova a cada quadro apresentado no Windows via `pkg/ui` (D3D12), em dois
tamanhos, por 60 s, e acompanha a memória do processo do início ao fim.

O portão pergunta se 450×700 cabe em **≤ 2 ms** e 1 MP em **≤ 4 ms** por envio,
sustentado por 60 s, sem crescer memória. O harness testa os dois caminhos de
envio do `pkg/ui` na versão presa (Blood v0.0.19, commit
`0154c82ca169f3809c1c4db43080b37073abb193`):

- `image`: `Window.replace_image` em 3 `ImageId` rotativos (imagens internas do
  `pkg/ui`), que é o caminho natural da prévia do bloco;
- `external`: `Window.upload_external` + `ImageId.external` em 3
  `ExternalSlot`s (`CAP_EXTERNAL_TEX`), que é a primeira alternativa da spec.

Os dois caminhos terminam no mesmo `upload_rgba_to_tex` do host Windows
(`pkg/ui/win/d3d12_win.c`), que cria textura + buffer de upload novos a cada
chamada e chama `wait_gpu_idle` duas vezes (antes e depois do
`CopyTextureRegion`).

## Arquivos

| Arquivo | Papel |
|---|---|
| `main.blood` | Programa Blood do portão (`g3.main`). Auto-verifica e sai `0` só com tudo aprovado; grava o log em stderr e o screenshot `g3-harness-window.png` no diretório de trabalho. |
| `package.blood` | Manifesto do pacote `g3`, copiado pelo build para `pkg/g3/` no checkout do Blood. |
| `build-g3.ps1` | Copia o harness para `<BloodSource>/pkg/g3/` e compila com o `blood.exe` do artefato G1, carregando `vcvars64.bat` e o LLVM do host. |
| `run-g3.ps1` | Orquestra N execuções para um tamanho/modo, acompanha WorkingSet/PrivateMemorySize do processo pelo sistema, confere código de saída, log e screenshot e imprime uma linha resumida por execução. |

## Como rodar

Pré-requisitos: o artefato `blood-windows-x86_64` do G1 (run verde `51431263435`),
um checkout do Blood no commit preso (`C:\temp\blood-src`), Visual Studio C++ x64
e LLVM.

```powershell
# build (esta máquina)
pwsh -File tools/g3/build-g3.ps1 `
    -BloodSource 'C:\temp\blood-src' `
    -BloodCompiler 'C:\temp\blood-g2\compiler\blood.exe' `
    -OutDir 'C:\temp\blood-g3'

# série de 3 execuções de 60 s em 450x700 (modo padrão image)
pwsh -File tools/g3/run-g3.ps1 -Exe 'C:\temp\blood-g3\g3.exe' `
    -Size '450x700' -Mode image -Seconds 60 -Runs 3 `
    -OutDir 'C:\temp\blood-g3\official\450-series'

# execuções isoladas (uma por invocação), 1 MP e modo external
pwsh -File tools/g3/run-g3.ps1 -Exe 'C:\temp\blood-g3\g3.exe' `
    -Size '1000x1000' -Mode image -Seconds 60 -Runs 1 `
    -OutDir 'C:\temp\blood-g3\official\1mp-iso'
pwsh -File tools/g3/run-g3.ps1 -Exe 'C:\temp\blood-g3\g3.exe' `
    -Size '450x700' -Mode external -Seconds 60 -Runs 1 `
    -OutDir 'C:\temp\blood-g3\official\450-ext'
```

O `run-g3.ps1` aceita `-Size 450x700|1000x1000|64x64|16x16`. `64x64`/`16x16`
são sondas de custo fixo (não fazem parte do veredito do portão). Ele sai `0`
quando todas as execuções terminaram com veredito válido (`PASS` ou `FAIL` do
portão) e `1` se alguma execução quebrou.

## O que o harness faz e confere

- Abre a janela D3D12 (`Window.open`, `SurfaceMode.Standard {}`, 800×600) e um
  `ui.Scene` com uma imagem em tela cheia (`v.image`).
- **Auto-checagem de conteúdo (anti-cache)**: envia um sólido vermelho, desenha
  offscreen, lê de volta o pixel central em BGRA8; repete com verde; exige
  vermelho e depois verde distintos. Isso prova que o novo envio chegou à GPU e
  não é cache. Depois preenche o buffer com um padrão de base.
- **Aquecimento**: 120 quadros a ~60 Hz (2 s), criando/envios nos 3 slots; ao
  fim tira a fotografia de memória inicial.
- **60 s medidos** a 60 Hz alvo (início de quadro a cada 16,667 ms; se o trabalho
  passar do período o quadro escorrega e o FPS cai). A cada quadro:
  1. altera o buffer de pixels (faixa de 8 linhas colorida que percorre a
     imagem + contador único do quadro nos primeiros bytes — conteúdo diferente
     em todo quadro);
  2. mede o tempo de parede do envio da textura nova (`replace_image` ou
     `upload_external`), rotacionando 3 slots como no desenho da prévia;
  3. marca o `Scene` inválido, chama `step_with` (desenho/encode) e `present`;
  4. mede `present` (parede), passo e carimbo separadamente;
  5. a cada 1 s amostra `std.perf.rss_bytes()` (`K32GetProcessMemoryInfo`,
     WorkingSetSize) e guarda quartis e máximo.
- No fim calcula p50/p95/máx do envio (percentil pelo índice `(n-1)*p/100`
  sobre a amostra ordenada), FPS sustentado (`frames*1e9/elapsed_ns`),
  WorkingSet inicial/quartis/fim/máx/pico e delta do heap Blood
  (`std.perf.heap_bytes`/`heap_allocs`), grava screenshot e fecha a janela.
- Critérios de `PASS` no próprio harness:
  - auto-checagem `changed=true`, `warmup_fail=0`, todos os quadros apresentados;
  - `upload_p95 <= 2000 µs` (450×700) ou `<= 4000 µs` (1 MP), sem falhas de envio;
  - FPS sustentado `>= 58 fps` (alvo 60 Hz);
  - WorkingSet fim `<=` início + 4 MB, pico `<=` início + 16 MB, heap Blood
    `<=` + 1 MB;
  - janela fechada (`is_open == false`).

Os números por execução saem em linhas `g3: upload`, `g3: present`, `g3: frames`,
`g3: memory` no log; o runner ainda registra amostras independentes de
WorkingSet/PrivateMemorySize do processo pelo sistema a cada 250 ms.

## Resultado medido (23/12/2026, máquina de referência)

RTX 5060 / driver 621.47, Windows 11 Pro 26300, Blood v0.0.19 (`0154c82c`),
janela 800×600, 60 s medidos por execução após 120 quadros de aquecimento.
8 execuções do modo `image` (série de 3 + 2 isoladas por tamanho), 2 do modo
`external` (1 por tamanho) e 1 sonda 64×64. Logs e PNGs em
`C:\temp\blood-g3\official\`.

| Caso | Envio p50 (µs) | Envio p95 (µs) | Envio máx (ms) | Frames > alvo | FPS sustentado | WorkingSet início → fim |
|---|---:|---:|---:|---:|---:|---:|
| 450×700 `image` (5 execuções) | 2.776–3.253 (mediana 2.907) | 3.687–5.449 (mediana 4.040) | 28–86 | 3.538–3.595 de ~3.580 (≥99,9%) | 59,0–59,9 | delta −1,1 a +0,33 MiB; fim 114,6–116,1 MiB; pico 117,3 MiB |
| 1 MP (`1000×1000`) `image` (5 execuções) | 3.500–3.659 (mediana 3.580) | 3.999–7.254 (mediana 6.092) | 27–59 | 179–764 de ~3.580 (5,0%–21,4%) | 59,6–60,0 | delta −3,6 a −10,7 MiB; fim 116,9–123,9 MiB; pico 127,8 MiB |
| 450×700 `external` (1) | 2.731 | 5.538 | 43,0 | 3.585/3.585 (100%) | 59,75 | 115,6→114,5 MiB (−1,1 MiB); pico 115,7 MiB |
| 1 MP `external` (1) | 3.574 | 4.869 | 56,7 | 519/3.577 (14,5%) | 59,62 | 127,6→124,0 MiB (−3,6 MiB); pico 127,8 MiB |
| Sonda fixa `64×64` (1) | 2.316 | 2.882 | 28,4 | 3.404/3.598 (94,6%) | 59,96 | 111,5→114,1 MiB (+2,6 MiB); pico 114,1 MiB |

Em todas as execuções: auto-checagem `red_ok=true green_ok=true changed=true`,
`upload_fail=0`, `present` p50 **0,22–0,37 ms**, `step_with` médio **0,036–0,048 ms**,
carimbo do padrão **~0,001–0,002 ms**, delta do heap Blood **512 B / 5 alocações**
(estável, não cresce com os quadros) e memória sem crescimento sustentado
(delta negativo ou ≤ +0,33 MiB nas séries de 60 s).

**Veredito do portão G3: NÃO PASSA.** 450×700 fica em ~2,9 ms p50 / ~4,0 ms p95
(meta ≤ 2 ms) em 5/5 execuções. 1 MP fica em ~3,5–3,7 ms p50, mas o p95 varia de
4,0 a 7,3 ms (meta ≤ 4 ms): 1/5 execuções passa raspando (p95 3,999 ms), 4/5
falham por p95 e todas as 5 têm de 5% a 21% dos quadros acima de 4 ms. A
memória não cresce e a animação continua perto de 60 fps porque o envio (~3–4 ms)
cabe no período de 16,7 ms; o que quebra é a latência por envio, não a fila nem
o FPS. A sonda 64×64 (16 KB) já custa ~2,3 ms p50, mostrando que o custo é
dominado por overhead fixo por chamada (duas esperas `wait_gpu_idle` +
criação/liberação de textura e buffer de upload), não pela cópia dos pixels.

## Recomendação (para o design da prévia dos blocos)

1. **Texturas externas do `pkg/ui` não resolvem sozinhas**: no commit preso,
   `upload_external` chama o mesmo `ui_gpu_upload_external_pixels` →
   `upload_rgba_to_tex` com as mesmas duas esperas; os números do modo `external`
   são equivalentes aos do modo `image`. `bind_external` só existe para macOS
   (`blood_mac_set_external_texture`); não há equivalente Windows.
2. **Correção proposta ao projeto (não implementada neste portão)**: alterar o
   caminho de upload do host Windows do `pkg/ui` (`pkg/ui/win/d3d12_win.c`) para
   eliminar o `wait_gpu_idle` duplo e a criação/liberação de textura + staging a
   cada chamada — por exemplo, reutilizar uma textura/slot e um buffer de upload
   persistente (ou um ring de upload) e agendar o `CopyTextureRegion` na lista de
   comandos do quadro, sincronizando só o fence do slot antigo (como o ring de
   render já faz com `ring_fence`). Alternativa: expor no Windows um
   `bind_external` de textura nativa, para o app entregar a textura D3D12 que já
   preencheu. Como o projeto não aceita contribuições externas, a alteração fica
   numa cópia local pequena e documentada do `pkg/ui` (licença MIT).
3. **Impacto na prévia (#45/#46)**: enquanto a correção não existir, não contar
   com troca de textura por quadro a 2/4 ms; o portão mostra que 450×700 não cabe
   em 2 ms e 1 MP fica no limite/estoura 4 ms. A prévia deve evitar reenvio de
   textura a cada quadro (reutilizar textura e atualizar só quando o conteúdo
   mudar, ou aceitar o custo medido) até a correção no `pkg/ui`.
