# Corpus de referência

Todas as imagens são desenhadas proceduralmente por `bench/generate-corpus.mjs` com
`@napi-rs/canvas`: nada de arte de personagem, captura de terceiros ou material com
direitos autorais. O próprio repositório detém o resultado (licença de geração livre).

## Arquivos

| Arquivo                            | Dimensões                     | Observação                                  |
| ---------------------------------- | ----------------------------- | ------------------------------------------- |
| `png-9x14-portrait-450x700.png`    | 450 × 700                     | Card Carta 2× (9:14)                        |
| `png-14x9-landscape-700x450.png`   | 700 × 450                     | Carta 2× deitada (14:9)                     |
| `png-4x5-portrait-800x1000.png`    | 800 × 1000                    | 4:5                                         |
| `png-3x4-portrait-900x1200.png`    | 900 × 1200                    | 3:4                                         |
| `png-2x3-portrait-1000x1500.png`   | 1000 × 1500                   | 2:3                                         |
| `png-1x1-square-800x800.png`       | 800 × 800                     | 1:1                                         |
| `png-16x9-landscape-1920x1080.png` | 1920 × 1080                   | 16:9                                        |
| `png-21x9-wide-1680x720.png`       | 1680 × 720                    | 21:9                                        |
| `png-alpha-square-512x512.png`     | 512 × 512                     | RGBA com transparência real                 |
| `jpeg-12mp-4000x3000.jpg`          | 4000 × 3000 (12 MP)           | JPEG qualidade 85, com grão                 |
| `gif-card-450x700-150f.gif`        | 450 × 700 × 150               | GIF animado, 40 ms/quadro, loop infinito    |
| `video-450x700-30fps-2s.mp4`       | 450 × 700, 30 fps, 60 quadros | H.264, 2 s (gerado pelo ffmpeg local)       |
| `manifest.json`                    | —                             | Nomes, bytes, SHA-256, formatos e metadados |

O `manifest.json` registra `"status": "pending"` se o gerador rodar sem `ffmpeg` no
PATH; nesta máquina o vídeo foi gerado.

## Regenerar

```powershell
node bench/generate-corpus.mjs
```

Os desenhos e sementes são fixos; os PNGs, JPEG e GIF saem iguais. O MP4 usa o
`ffmpeg` local e o x264 (em outra versão do x264 o hash do MP4 pode mudar).
