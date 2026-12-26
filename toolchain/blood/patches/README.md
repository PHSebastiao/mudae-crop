# Patches locais do Blood (mitigação do G3 — issue #71)

Série pequena e documentada de patches sobre o código-fonte do Blood preso em
[`../versions.env`](../versions.env) (v0.0.21, commit
`37743b769c9addf5c6ed0357caede6d6e8979992`). O projeto Blood não aceita
contribuições externas; a licença MIT permite manter esta cópia local mínima.

O passo de aplicação fica isolado no bloco **"1b. Apply local Blood patches"**
de [`../windows-build.ps1`](../windows-build.ps1): ele aplica todos os
`*.patch` deste diretório, em ordem lexicográfica, com `git apply --check`
antes de cada `git apply` — se algum não aplicar limpo no commit preso, o build
falha alto. O caminho Linux (`linux-emit-ir.sh` / `linux-seed.sh`) não aplica
nem conhece estes patches.

Os patches aplicados ficam registrados em `BUILD-INFO.json` (artefato
`blood-windows-x86_64`) no campo `patches_applied`, com nome do arquivo, caminho
no repositório e SHA-256.

## Série

| Patch | Notas | Alvo | Efeito |
|---|---|---|---|
| `0001-pkg-ui-win-persistent-texture-upload.patch` | [`0001-pkg-ui-win-persistent-texture-upload.md`](0001-pkg-ui-win-persistent-texture-upload.md) | `pkg/ui/win/d3d12_win.c` | Textura persistente por slot + anel de staging persistente + fence apenas do slot substituído; elimina as duas esperas `wait_gpu_idle` e a criação/liberação de textura e staging a cada envio. |

## Só na cópia local

O app compila `packages/ui`, então mudanças que só ele usa ficam lá, sem patch
no fonte do Blood. Refaça-as ao atualizar a cópia:

- `packages/ui/step.blood`: `Scene.reveal(id)` pública (issue #87). É o corpo de
  `reveal_focused_scroll` recebendo o alvo, para o tour trazer à vista um item
  rolado para fora.
- `packages/ui/win/shell_win.c` e `packages/ui/linux/{shell,wayland,x11}_linux.*`:
  o botão do meio chega ao app (issue #88), nos bits 16–17 de `mods` que o
  `button_from_mods` já lia. Só o esquerdo era enviado.

## Contexto (medido no G3, issue #31)

No commit preso, `upload_rgba_to_tex` em `pkg/ui/win/d3d12_win.c` criava uma
textura nova e um buffer de upload novos a cada chamada, copiava os pixels e
chamava `wait_gpu_idle` **antes e depois** do `CopyTextureRegion`. A sonda de
16 KB já custava ~2,3 ms p50; 450×700 ficava em ~2,9 ms p50 (meta ≤ 2 ms) e
1 MP em ~3,6 ms p50 / ~6,1 ms p95 (meta ≤ 4 ms). O custo era dominado pelo
overhead fixo por chamada (duas esperas de fila + criar/liberar recursos), não
pela cópia dos pixels.

## Aplicar e validar localmente

```sh
# num checkout limpo do Blood no commit preso:
git -C /caminho/blood-src apply --check toolchain/blood/patches/0001-pkg-ui-win-persistent-texture-upload.patch
git -C /caminho/blood-src apply         toolchain/blood/patches/0001-pkg-ui-win-persistent-texture-upload.patch
```

Depois compile o harness do G3 contra esse checkout (`tools/g3/build-g3.ps1`) e
rode `tools/g3/run-g3.ps1` para 450×700 e 1 MP. O smoke nativo do próprio Blood
(`pkg/ui/win/smoke_win.c`, compilado com `-DUI_WIN_TEST`) também cobre upload
repetido no mesmo slot, textura externa BGRA, leitura de volta e recuperação de
device removido.

## Rebasear quando o pin do Blood subir

1. Atualize `BLOOD_COMMIT`/`BLOOD_VERSION` em `toolchain/blood/versions.env` e
   faça um checkout limpo do novo commit.
2. Tente aplicar a série sem forçar:

   ```sh
   git -C /caminho/blood-src apply --check toolchain/blood/patches/*.patch
   ```

3. Se algum patch falhar, aplique com `git apply --reject` e reconcilie os
   hunks na mão, olhando as funções/estruturas afetadas em
   `pkg/ui/win/d3d12_win.c`:
   - `TexSlot` (campo `fmt`) e `struct UiGpu` (campo do anel de upload:
     `upload_stage`, `upload_stage_ptr`, `upload_slot_bytes`,
     `upload_allocs[UPLOAD_RING]`, `upload_cmd`, `upload_fence[UPLOAD_RING]`,
     `upload_ix`);
   - `release_gpu_objects` (unmap/release do staging, command list, allocators e
     limpeza das fences) e `create_gpu_objects` (allocators/command list de
     upload dedicados + dummy 1×1 usando `upload_rgba_to_slot`);
   - `ensure_upload_stage` e `upload_rgba_to_slot` (o caminho rápido reutiliza
     textura e staging e só espera `upload_fence[ri]`; o caminho lento de
     mudança de forma/formato continua com um `wait_gpu_idle`);
   - `ui_gpu_upload_image` e `ui_gpu_upload_external_pixels` (reutilizam o
     `TexSlot` persistente e só reescrevem o SRV quando a textura é recriada).
4. **Se o upstream já tiver corrigido o upload** (por exemplo, também removendo
   o `wait_gpu_idle` duplo e criando textura/staging persistentes), **descarte o
   patch** em vez de rebaseá-lo e re-rode o G3 com o pin novo.
5. Regenere o patch a partir do checkout limpo e atualize o README da série:

   ```sh
   git -C /caminho/blood-src diff --no-color -- pkg/ui/win/d3d12_win.c \
     > toolchain/blood/patches/0001-pkg-ui-win-persistent-texture-upload.patch
   ```

6. Rode o workflow `blood-windows.yml` (`workflow_dispatch`) para publicar um
   artefato novo com o `BUILD-INFO.json` contendo os patches, re-rode o G3 e
   atualize o run padrão em `.github/workflows/ci.yml`.
