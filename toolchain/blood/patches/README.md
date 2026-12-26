# O que `packages/ui` tem de diferente do upstream

O app compila `packages/ui`, uma cópia reduzida do `pkg/ui` do Blood 0.0.19. O
compilador não leva patch nenhum. Refaça o que segue ao atualizar a cópia:

- `packages/ui/win/d3d12_win.c`: textura persistente por slot e anel de staging
  (issue #71). O patch original, contra o upstream, e as medidas estão em
  [`0001-pkg-ui-win-persistent-texture-upload.md`](0001-pkg-ui-win-persistent-texture-upload.md).
- `packages/ui/step.blood`: `Scene.reveal(id)` pública (issue #87). É o corpo de
  `reveal_focused_scroll` recebendo o alvo, para o tour trazer à vista um item
  rolado para fora.
- `packages/ui/win/shell_win.c` e `packages/ui/linux/{shell,wayland,x11}_linux.*`:
  o botão do meio chega ao app (issue #88), nos bits 16–17 de `mods` que o
  `button_from_mods` já lia. Só o esquerdo era enviado.

Correções trazidas do upstream (até a 0.0.24):

- `win/shell_win.c`: o destaque apaga quando o ponteiro sai da janela e a roda
  acerta o que está sob ele (#4686); ícone do executável na janela (#6626).
- `win/shell_win.c`, `linux/shell_linux.c`: chave de medida de fonte (#3922).
- `linux/wgpu_linux.c`: sem placa com Vulkan, a abertura falha com aviso em vez
  de abortar (#4250).
- `linux/wayland_linux.c`, `linux/x11_linux.c`: a posição do ponteiro chega
  antes da roda e ao entrar na janela (#4477).
