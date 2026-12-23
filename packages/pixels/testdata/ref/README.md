# Referências do render (`mudae_crop.pixels`, issue #37)

PNGs RGBA8 em `packages/pixels/testdata/ref/`, gerados por `plan` +
`render_frame_serial` a partir do corpus em `bench/corpus/`. O teste
`packages/pixels/reference_tests.blood` compara cada saída com `image.diff` em
tolerância de 1 LSB por canal (diferenças de arredondamento entre Linux e
Windows).

| Arquivos | Origem | Configuração |
| --- | --- | --- |
| `alpha-{fit,pad,full-width,full-height}-t{0..3}.png` | `png-alpha-square-512x512.png` | Razão 16:9, saída 320×180, pad `#C86432`, quatro modos × quatro giros |
| `landscape-fit-t{0..3}.png` | `png-16x9-landscape-1920x1080.png` | Razão Mudae, Fit, Carta 1× (225×350), quatro giros |
| `portrait-card1-t{0..3}.png` | `png-9x14-portrait-450x700.png` | Razão Mudae, Fit, Carta 1× (225×350), quatro giros |
| `portrait-upscale.png` | `png-9x14-portrait-450x700.png` | Ampliação 1,2× (540×840), bicúbica |
| `jpeg-card2-t{0,3}.png` | `jpeg-12mp-4000x3000.jpg` | Razão Mudae, Fit, Carta 2× (450×700), giros 0 e 3 |

Para regenerar, rode um teste temporário que leia o corpus, chame
`plan`/`render_frame_serial` com essas configurações e grave
`image.png_encode(saída)` com `std.sys.Fs.write`; confira visualmente e rode
`blood test -k reference` nos dois compiladores.
