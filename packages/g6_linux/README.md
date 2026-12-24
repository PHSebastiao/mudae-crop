# g6_linux — harness da camada de plataforma do Linux (issue #44)

Exercita os serviços reais de `mudae_crop.os` pela linha de comando, sem
janela própria. A verificação é a saída (`g6_linux: ...` em stderr) e os
efeitos: arquivo escolhido no diálogo, bytes gravados do clipboard, link
aberto pelo portal/xdg-open. Fora do app de propósito.

## Compilar

```bash
blood build g6_linux.main -o /tmp/g6_linux
```

Precisa dos headers do GIO no Linux (o pacote `os` liga `gio-2.0` na
portal XDG): no Arch, `glib2-devel`; no Debian/Ubuntu, `libglib2.0-dev`.

## Uso

```
g6_linux dialog                     diálogo de arquivo (portal → zenity → kdialog)
g6_linux folder                     diálogo de pasta
g6_linux clip-read-image <saida>    imagem do clipboard para um arquivo
g6_linux clip-read-text             texto do clipboard
g6_linux clip-write-text <texto>    texto para o clipboard
g6_linux clip-read-files            arquivos (text/uri-list) do clipboard
g6_linux shelf-open <uri>           abrir link (portal OpenURI → xdg-open)
g6_linux shelf-reveal <caminho>     mostrar na pasta (xdg-open da pasta pai)
```

Códigos de saída: 0 ok, 2 uso, 3 cancelado/vazio, 5 erro do serviço,
6 erro de E/S.

## Roteiro de verificação real (Wayland, sessão do Hyprland)

```bash
# imagem real no clipboard (um print) e leitura de volta byte a byte
grim -g "$(slurp)" /tmp/print.png
wl-copy --type image/png < /tmp/print.png
g6_linux clip-read-image /tmp/volta.png   # e conferir cmp/tamanho
g6_linux clip-write-text "texto de volta"
wl-paste -n                                # confere o texto
wl-copy --type text/uri-list -- bench/corpus/png-1x1-square-800x800.png  # uri-list via wl-copy de arquivo não; usar um gerenciador de arquivos
g6_linux shelf-open https://blood-lang.org
g6_linux shelf-reveal bench/corpus/png-1x1-square-800x800.png
MUDAE_CROP_NO_PORTAL=1 g6_linux dialog    # força zenity/kdialog: sem eles, Unsupported traduzido no log
```

O diálogo pela portal abre a janela do seletor do ambiente na sessão;
escolher um arquivo de `bench/corpus/` deve imprimir
`dialog picked: <caminho>` e sair 0.

## Evidência da issue #44 (acer, Hyprland/Wayland, 2026-12-23)

- `dialog`: portal XDG escolheu
  `bench/corpus/png-1x1-square-800x800.png` (exit 0). Cancelar devolve
  cancelamento sem cair nos reservas.
- `clip-read-image`: print do `grim` colado com `wl-copy --type
  image/png`, lido de volta byte a byte (`cmp` idêntico, 222508 bytes).
- `clip-write-text` + `wl-paste -n`: texto de ida e volta conferido.
- `clip-read-files`: URI do corpus via `wl-copy --type text/uri-list`
  decodificada para o caminho.
- X11 (sobre XWayland, `DISPLAY=:0`, `xclip` instalado): texto e imagem
  nos dois sentidos, imagem byte-idêntica.
- `shelf-open`: portal `OpenURI` abriu o Chromium em blood-lang.org.
- `shelf-reveal`: abriu o Nautilus em `bench/corpus` (destacado via
  `sh -c`, porque o `xdg-open` direto pode esperar o gerenciador fechar).
- `MUDAE_CROP_NO_PORTAL=1 g6_linux dialog` sem zenity/kdialog instalados:
  `DialogError.Unsupported` (exit 5 do harness).
- App real: abriu com `MUDAE_CROP_DIAG=1` mostrando
  `platform linux=true drop=false limitations=true`; Ctrl+O chamou a
  portal, o arquivo do corpus foi escolhido e o caminho apareceu na tela
  vazia, com o convite sem soltar e o texto de limitações.

Limitação medida: com a portal aberta a partir da janela do app, a
thread principal bloqueia no loop aninhado do GIO e o ambiente pode
mostrar "o aplicativo não está respondendo" (ping do Wayland) — em
"Esperar" a escolha conclui e o app retoma. Ver o comentário em
`Dialogs.Live` em `packages/os/os.blood`. O harness não tem janela e não
sofre isso. A escolha de pasta pela portal usa a opção `directory` do
`OpenFile` (esta versão do portal não tem `OpenDirectory`); a seleção
nela não foi concluída por automação de teclado sintético, mas o caminho
da resposta é o mesmo do arquivo, já provado.
