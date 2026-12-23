# Referências da paleta (`brejelinha.pixels`, issue #39)

Valores travados em `packages/pixels/palette_tests.blood` para a extração real
(`extract_palette`): render sem borda com `plan` + `render_frame_serial` no
lado maior de até 128 px, usando o `lod` da pirâmide, contagem por cobertura
sobre a cor de preenchimento e agrupamento em Oklab.

| Caso | Corpus | Configuração | Amostra | Cores (branco primeiro) |
| --- | --- | --- | --- | --- |
| `alpha-square-fit` | `png-alpha-square-512x512.png` | Razão Square, Fit, pad `#FFFFFF` | 128×128, LOD 2, 8648 px contados | `#FFFFFF` W; `#FBF8D2` D 484; `#F3EB7A` D 439; `#F251DF` D 432; `#BEFCA4` D 428; `#6CDFEC` D 325; `#EC6B66` V 233; `#7AFCCB` V 291; `#BB55FB` V 44; `#73C3EA` F 261 |
| `alpha-mudae-pad` | `png-alpha-square-512x512.png` | Razão Mudae, Pad, pad `#102030` | 82×128, 10496 px contados | `#FFFFFF` W; `#102030` D 7498; `#182F35` D 468; `#253F3B` D 276; `#C528B8` D 177; `#908F20` D 132; `#7ABD69` D 130; `#BB2F45` V 68; `#6BEDBD` V 99; `#502BA3` V 43 |
| `jpeg12mp-mudae-fit` | `jpeg-12mp-4000x3000.jpg` | Razão Mudae, Fit, pad `#FFFFFF` | 82×128, LOD 4, 10496 px contados | `#FFFFFF` W; `#3C6D14` D 1792; `#A0D24B` D 1277; `#898A24` D 926; `#99C23E` D 862; `#26610F` D 805; `#63711A` D 788; `#61D2CC` V 254; `#6CDCA2` V 67; `#59C2D8` V 24 |

Legenda: W = branco fixo (`count`/`share` 0), D = dominante, V = vibrante,
F = sobra de preenchimento por cobertura. O total máximo é 10 cores incluindo o
branco; a cor de preenchimento do documento é devolvida à parte em
`Palette.pad_color` e aparece nas cores quando o modo Pad a pinta no recorte.

A fusão em Oklab parte de um limiar de 0,04 e relaxa pela metade até restarem
pelo menos 4 cores (piso 1e-6; no piso só cores idênticas ficam juntas). A
duplicata vibrante usa 0,045 de distância em Oklab. As referências foram
conferidas nos dois compiladores unificados (Linux e Windows).

Para regenerar, rode um teste temporário que decodifique o corpus, monte
`Pyramid`/`SourceInfo`, chame `extract_palette(doc, info, mut pyramid)` e grave
`PaletteColor.hex`, papel e contagem.
