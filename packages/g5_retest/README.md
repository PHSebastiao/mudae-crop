# g5_retest — reteste do portão G5 no Linux com GPU real (issue #33)

Mesmo molde instrumentado do `tools/g2` (issue #30), adaptado como pacote do
workspace para rodar no Linux: abre a janela 800×600, apresenta quadros,
conta teclado/mouse crus e mensagens de UI, recebe `post_event` de uma tarefa
em outra thread (latências no log) e fecha limpo com exit 0 só se tudo
conferir. Alvo de 126 quadros (o G2 usava 45). Saída em stderr com prefixo
`g5:`; o `fps_target_reached` carimba o tempo até o alvo de quadros.

## Pré-requisitos de build/run no Linux

- Compilador Blood preso (`toolchain/blood/versions.env`, v0.0.19 @
  `0154c82c`), artefato `blood-linux-x86_64` do run `51462803539`.
- Clang 16+ e `lld` no PATH.
- **wgpu-native v29** em `/usr/local` (`include/webgpu/*.h` +
  `lib/libwgpu_native.so`): o `packages/ui` procura os headers só via
  `-I/usr/local/include` e a lib via `-L/usr/local/lib`
  (`optional=wgpu_native`). Sem isso o binário sai com o renderer stub
  ("built without webgpu headers").
- Injeção de entrada para as rodadas automatizadas: Wayland = `wtype`
  (teclado) + `ydotool`/`ydotoold` via uinput (mouse); X11 = `xdotool`.

## Como rodar

```bash
blood build g5_retest.main -o /tmp/g5_retest
# Wayland nativo (Hyprland): DISPLAY removido força o caminho Wayland
env -u DISPLAY WAYLAND_DISPLAY=wayland-1 /tmp/g5_retest
# X11 sobre XWayland: WAYLAND_DISPLAY removido força o caminho XCB
env -u WAYLAND_DISPLAY DISPLAY=:0 /tmp/g5_retest
```

Sem injeção externa o harness roda até o timeout interno de 20 s e sai 10
(faltam clique/espaço/`a`). Com a injeção, sai 0 sozinho.

## Adaptações em relação ao `tools/g2`

- Pacote do workspace (`packages/g5_retest/`), título/caminho de screenshot
  próprios, alvo de 126 quadros, log do primeiro/ todos os `EV_DOWN` (pt ×16)
  e carimbo `fps_target_reached`.
- Fonte: no Windows o G2 abortava (exit 3) se a fonte não vinculasse; no
  Linux o host de texto tem fallback de fontconfig e o app não vincula fonte
  explicitamente. Aqui a ligação (`DejaVu Sans` → `Liberation Sans` →
  `Noto Sans`, tentada de novo após o primeiro quadro) é só diagnóstico.
- `readback_ok` e `screenshot` **não** entram no passe: no host Linux o
  `ui_gpu_read_pixels` só lê o alvo headless (retorna 0 em janela), então
  `pixel_size` vem 0×0 e screenshot false sempre no Linux. Ficam logados;
  a prova de renderização é o `present_us` por quadro + captura externa.

## Limitação conhecida (driver Haswell)

Nesta máquina o único ICD com device é o HasVK (conformance 0.0.0.0), e o
wgpu-hal esconde adapters não-conformes por padrão
("vulkan found no adapters"). O commit irmão nesta branch liga a flag
upstream `WGPUInstanceFlag_AllowUnderlyingNoncompliantAdapter` na criação da
instância em `packages/ui/linux/wgpu_linux.c`; **sem esse commit o harness
nem abre a janela neste hardware** (exit 2, `window_open_failed`).
