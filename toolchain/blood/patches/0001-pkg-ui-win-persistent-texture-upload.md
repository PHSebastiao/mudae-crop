# 0001 — Upload de textura persistente no host D3D12 do Windows

Arquivo: [`0001-pkg-ui-win-persistent-texture-upload.patch`](0001-pkg-ui-win-persistent-texture-upload.patch)
Alvo: `pkg/ui/win/d3d12_win.c` (somente este arquivo)
Base: Blood v0.0.21 @ `37743b769c9addf5c6ed0357caede6d6e8979992` (rebaseado na issue #74; o `d3d12_win.c` upstream é o mesmo blob do pin v0.0.19 anterior)

## O quê

Substitui `upload_rgba_to_tex` por `upload_rgba_to_slot`, que:

- mantém **uma textura persistente por slot** (`TexSlot` em `g->images[]`,
  `g->externals[]` e o dummy 1×1); mesma largura/altura/formato reutiliza a
  textura sem recriar nem reescrever o SRV;
- mantém um **anel de staging persistente** de 3 slots mapeados em CPU
  (`UPLOAD_RING`, cada slot alinhado a `D3D12_TEXTURE_DATA_PLACEMENT_ALIGNMENT`)
  e um **command list/allocators dedicados** de upload;
- no envio normal (mesmo tamanho/formato), copia os pixels para o slot do anel,
  grava `CopyTextureRegion` + barriers (PIXEL_SHADER_RESOURCE → COPY_DEST →
  PIXEL_SHADER_RESOURCE) num command list curto, submete na fila e sinaliza o
  fence — sem esperar a GPU ociosa. Antes de reutilizar um slot do anel, espera
  **somente** o fence daquele upload anterior (`upload_fence[ri]`);
- em mudança de tamanho/formato (ou criação do slot), mantém um caminho lento
  seguro: um único `wait_gpu_idle`, cria a textura nova, só então libera a
  antiga e marca `tex_changed` para o chamador reescrever o descritor SRV;
- libera staging, command list, allocators e fences no `release_gpu_objects`
  (usado também na recuperação de device removido) e cria os objetos de upload
  em `create_gpu_objects` antes do dummy.

## Por quê

O G3 (issue #31) mediu que o custo de `replace_image` / `upload_external` no
Windows era dominado por overhead fixo: duas chamadas `wait_gpu_idle`
(`Signal` + `WaitForSingleObject`) e criação/liberação de textura + staging de
upload a cada chamada. A sonda de 16 KB já custava ~2,3 ms p50; 450×700 ~2,9 ms
p50/p95 ~4,0 ms (meta ≤ 2 ms); 1 MP ~3,6 ms p50/p95 ~6,1 ms (meta ≤ 4 ms).
A cópia em si é barata; remover as esperas de fila e reutilizar recursos deve
deixar o envio dominado por `memcpy` + submissão de um command list curto.
Este é o caminho previsto na spec (§17, risco "enviar textura trava a animação
no Windows") e na mitigação da issue #71.

## Como rebasear

1. Num checkout limpo do novo commit preso, rode
   `git apply --check` neste patch. Se aplicar, rode o smoke do `pkg/ui/win`
   (`smoke_win.c` com `-DUI_WIN_TEST`) e o harness do G3 antes de seguir.
2. Se falhar, use `git apply --reject` e reconcilie os pontos abaixo pelo
   conteúdo das funções, não por número de linha:
   - `TexSlot` (campo `fmt`) e `struct UiGpu` (bloco "Persistent upload staging
     ring + dedicated command submission");
   - `ensure_upload_stage` / `upload_rgba_to_slot` (substituem
     `upload_rgba_to_tex`);
   - `release_gpu_objects` (limpeza do staging/upload_cmd/upload_allocs/fences);
   - `create_gpu_objects` (criar `upload_allocs`/`upload_cmd` antes do dummy e
     trocar a chamada `upload_rgba_to_tex` do dummy por `upload_rgba_to_slot`);
   - `ui_gpu_upload_image` e `ui_gpu_upload_external_pixels` (passar o
     `TexSlot` persistente, usar o `out_tex_changed` para decidir se reescreve
     `write_tex_srv`).
3. Se o upstream já tiver um upload persistente/sem espera dupla, **descarte
   este patch** e re-rode o G3 no pin novo.
4. Regenere o patch com `git diff --no-color -- pkg/ui/win/d3d12_win.c` e
   atualize os READMEs/versões descritos em [`README.md`](README.md).

## Cópia local do app (`packages/ui/`)

O app não compila o `pkg/ui` do checkout do Blood: usa a cópia local reduzida
`packages/ui/`, vinda do tag v0.0.19 (issue #43). Como o `d3d12_win.c` local
diverge do upstream só nas partes de swapchain/waitable, o
mesmo patch 0001 foi **portado hunk a hunk** para
`packages/ui/win/d3d12_win.c` (issue #71, remate) em vez de substituir o arquivo.
O resultado é o mesmo caminho quente: `TexSlot.fmt`, anel de staging
persistente `UPLOAD_RING`, command list/allocators dedicados e
`upload_rgba_to_slot` com fence por slot. A sonda G3 compilada contra a cópia
local mediu p50 de 0,13–0,15 ms em 450×700 e 0,26 ms em 1 MP (antes ~2,9 ms e
~3,6 ms).

## Verificação feita neste pin

- Rebase da issue #74 (pin v0.0.21): upstream **não** corrigiu o upload (o
  `d3d12_win.c` do tag continua com os dois `wait_gpu_idle` e criação por
  envio), então o patch foi mantido e regenerado a partir do checkout limpo
  do novo commit — `git apply --check` limpo e arquivo resultante idêntico
  ao do pin anterior (SHA-256 `2609f0a3bf2c0807627c243674c8d82bbede99d2363408f7dcc442a0978ffb20`).
  O patch antigo também aplicava limpo no v0.0.22.
- `tools/g3` (60 s, 3 slots rotativos, auto-checagem vermelho→verde): 450×700 e
  1 MP cumprem p95 ≤ 2 ms / ≤ 4 ms, FPS ≥ 58, WorkingSet e heap estáveis.
- `pkg/ui/win/smoke_win.c` (`--headless-render --both`): WARP e HW, 257×193
  ímpar, upload repetido no mesmo slot, textura externa BGRA, leitura de volta,
  recuperação de device removido e zero vazamento de handles.
