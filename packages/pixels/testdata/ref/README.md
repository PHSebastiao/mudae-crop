# Referências do render (`mudae_crop.pixels`, issues #37 e #38)

PNGs RGBA8 em `packages/pixels/testdata/ref/`, gerados pelo `plan` +
`render_frame_serial` completo (amostragem/preenchimento → nitidez → borda) a
partir do corpus em `bench/corpus/`. O teste
`packages/pixels/reference_tests.blood` compara cada saída com `image.diff` em
tolerância de 1 LSB por canal (diferenças de arredondamento entre Linux e
Windows); `sharpen-zero` também é comparado byte a byte com `portrait-card1-t0`.
Todas as referências antigas foram regeneradas com a borda branca padrão de
1 px do card 1×.

| Arquivos | Origem | Configuração |
| --- | --- | --- |
| `alpha-{fit,pad,full-width,full-height}-t{0..3}.png` | `png-alpha-square-512x512.png` | Razão 16:9, saída 320×180, pad `#C86432`, quatro modos × quatro giros |
| `landscape-fit-t{0..3}.png` | `png-16x9-landscape-1920x1080.png` | Razão Mudae, Fit, Carta 1× (225×350), quatro giros |
| `portrait-card1-t{0..3}.png` | `png-9x14-portrait-450x700.png` | Razão Mudae, Fit, Carta 1× (225×350), quatro giros |
| `portrait-upscale.png` | `png-9x14-portrait-450x700.png` | Ampliação 1,2× (540×840), bicúbica |
| `jpeg-card2-t{0,3}.png` | `jpeg-12mp-4000x3000.jpg` | Razão Mudae, Fit, Carta 2× (450×700), giros 0 e 3 |
| `sharpen-zero.png` | `png-9x14-portrait-450x700.png` | Nitidez 0, razão Mudae, Fit, Carta 1×, borda padrão 1 px |
| `sharpen-strong.png` | `png-9x14-portrait-450x700.png` | Nitidez 100, razão Mudae, Fit, Carta 1×, borda padrão 1 px |
| `border-1x.png` | `png-9x14-portrait-450x700.png` | Carta 1× (225×350), borda 1 px `#E6306A` |
| `border-2x.png` | `png-9x14-portrait-450x700.png` | Carta 2× (450×700), borda 1 px armazenada → traço 2 px |
| `border-fill.png` | `png-1x1-square-800x800.png` | Quadrado 32×32, borda 400 px (largura nativa 800) → lados se encontram, cor cheia |
| `border-rot90.png` | `png-9x14-portrait-450x700.png` | Giro de 90°, Carta 1×, borda 1 px `#E6306A` reta |

Para regenerar, rode um teste temporário que leia o corpus, chame
`plan`/`render_frame_serial` com essas configurações e grave
`image.png_encode(saída)` com `std.sys.Fs.write`; confira visualmente e rode
`blood test -k reference` nos dois compiladores.
