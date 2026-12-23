# Brejelinha em Blood — issue #35

Primeiro pedaço do reescrito da [spec](../docs/blood-rewrite/SPEC.md): o núcleo
sem janela, com modelo de documento comparável, proporções da M1, modos de
escala da M2 e um CLI que lê uma imagem parada e grava o PNG do card.

O Blood usado é o v0.0.19 preso no commit `0154c82ca169f3809c1c4db43080b37073abb193`
(ver `toolchain/blood/versions.env`). No Windows, o `blood.exe` sai do artefato
`blood-windows-x86_64` gerado pela pipeline G1 (issue #28).

## Layout

```
blood/
  workspace.blood              # membros: brejelinha, brejelinha.core, brejelinha.pixels
  package.lock                 # trava o pacote oficial image no ref v0.0.19
  brejelinha/                  # pacote app: CLI render (caps Fs Env Stdio Scheduler)
  brejelinha/core/             # pacote brejelinha.core: regras puras (caps [])
  brejelinha/pixels/           # pacote brejelinha.pixels: desenho simplificado (caps [.Scheduler])
```

Os nomes, pacotes e permissões seguem a seção 4 da spec. Nesta entrega só
existem os três pacotes necessários ao caminho completo; `anim`, `gif`, `net`,
`chest` e `os` entram no esqueleto da #29 e nos tickets seguintes. O pacote
oficial `image` é o único de fora do repositório, como a spec permite.

## Comandos

```sh
cd blood
blood check
blood test
blood build brejelinha.main -o brejelinha.exe

./brejelinha.exe render ../bench/corpus/png-9x14-portrait-450x700.png out.png \
    --ratio 9:14 --mode fit
node scripts/verify-corpus.mjs ./brejelinha.exe
```

O `render` aceita:

- `--ratio W:H` ou `mudae`, `mudae-landscape`, `square` (padrão `9:14`);
- `--invert` para virar a proporção (inclusive a personalizada);
- `--mode fit|pad|full-width|full-height` (aliases `cover`, `contain`, `width`,
  `height`, `cobrir`, `conter`, `largura`, `altura`);
- `--out native|card1|card2|WxH` (`native` usa o recorte arredondado e o teto de
  4096 px; `WxH` é personalizado sem trava de proporção);
- `--pad RRGGBB` para a cor de preenchimento dos modos que pintam fundo.

Códigos de saída: `0` sucesso, `1` falha de leitura/decodificação/escrita,
`2` uso inválido.

## Modelo de dados

Em `brejelinha.core`:

- `Ratio` — os 13 presets da M1 (Mudae 9:14 e 14:9, 4:5, 3:4, 2:3, 1:1, 16:9,
  21:9 e as inversas) mais `Custom { w, h }`; `invert`, `from_sides`, `parse`,
  `value`, `label` e `card_size` (Carta 225×350 / 450×700 e deitada).
- `ScaleMode` — `Fit` (Cobrir), `Pad` (Conter), `FullWidth`, `FullHeight`.
- `RectF`/`SizeF` e geometria base dos quatro modos, mais `clamp_rect` com o
  zoom mínimo `Fit/8` e limites de modo; rotação por trimestres.
- `Crop { rect, mode, quarter_turns }`, `OutSize { Native, Card { scale },
  Custom { w, h, locked } }`, `Rgb`, `Border`, `Upscale`, `Span`, `Speed`,
  `FrameEdit` e `SourceInfo { width, height, frames }`.
- `Doc` com os dez campos da seção 5, `@derive(Eq)`, **sem pixels** (`Vec<u8>`
  ou imagem não aparecem no tipo).
- `Doc.normalize(source)` é a única função que corrige valores fora do
  intervalo: proporção personalizada zerada/reduzida, recorte inválido ou fora
  dos limites, `quarter_turns % 4`, nitidez até 100, `Upscale.denoise` 0–3 e
  escala 1/2/4, `Speed` 25–400%, `trim` dentro dos quadros (e `None` em paradas),
  `FrameEdit` fora do intervalo descartado e atraso 20–655350 ms, `OutSize`
  limitado a 4096 px (com proporção preservada quando `locked`). É idempotente.

## O que ficou simplificado para o ticket de render (#37)

- O desenho usa `image.resample(..., .Bilinear)` sobre a origem inteira e
  depois compõe o recorte com preenchimento; não há Lanczos em alfa
  pré-multiplicado na redução nem bicúbica na ampliação, nem pirâmide de
  versões reduzidas, nem paralelismo por faixas (`par_for_chunks_mut`/SIMD).
- `border`, `sharpness` e `upscale` já existem no `Doc` e são normalizados, mas
  ainda não são aplicados no PNG desta entrega (tickets #38 e waifu2x).
- A rotação de 90° é uma cópia de pixels no renderer simplificado; a geometria
  completa de pan/zoom/encaixes e rotação é da #36.
- O PNG é escrito direto no caminho de saída; gravação atômica por temporário e
  renomeio, nome sem sobrescrever e limite de 30 MB ficam com a #41.
- A CLI aceita só imagem parada (primeiro quadro de GIF/WebP também funciona
  pelo `image.decode`); animação/vídeo ficam nos tickets de animação.

## Integração com o esqueleto da #29

- `blood/workspace.blood` já lista `brejelinha`, `brejelinha/core` e
  `brejelinha/pixels`; o esqueleto pode acrescentar os demais membros da seção 4
  e reutilizar os nomes `brejelinha.core` e `brejelinha.pixels`.
- `brejelinha.core` tem `caps: []` e não tem dependências; pode ser usado por
  `anim`, `gif` e pela interface sem arrastar I/O.
- `brejelinha.pixels` declara `caps: [.Scheduler]` como na spec (ainda sem usar
  tarefas nesta entrega); o pacote raiz declara a mesma capacidade para
  satisfazer a monotonicidade de dependência de workspace.
- `Doc.normalize(source)` já recebe `SourceInfo` sem pixels, então o depósito de
  origens pode alimentá-lo direto.
