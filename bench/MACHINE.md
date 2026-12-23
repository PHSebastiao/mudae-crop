# Máquina de referência

Máquina onde o corpus e as medidas do original foram gerados (23/12/2026).

| Item                | Detalhe                                                                                                                                         |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| CPU                 | AMD Ryzen 5 9600X 6-Core Processor — 6 núcleos, 12 threads, 3,9 GHz nominais                                                                    |
| Placa-mãe           | Colorful COLORFIRE B650M-MEOW WIFI ORANGE                                                                                                       |
| RAM                 | 32 GB DDR5 (2 × 16 GiB, 6000 MT/s configurados)                                                                                                 |
| GPU                 | NVIDIA GeForce RTX 5060, 8 GB (8151 MiB), driver NVIDIA 621.47 / Windows 32.0.16.2147; GNOME/desktop na RTX, iGPU AMD Radeon integrada presente |
| Monitor             | 1920 × 1080, 120 Hz, escala do Windows 96 DPI = 100 %                                                                                           |
| SO                  | Windows 11 Pro 10.0.26300 (build 26300), 64 bits                                                                                                |
| Runtime do original | WebView2 159.0.4402.78                                                                                                                          |
| Node                | v26.7.0 (npm 11.19.0)                                                                                                                           |
| `@napi-rs/canvas`   | 0.1.80 (devDependency do repo)                                                                                                                  |
| ffmpeg              | N-122319-gf6a95c7eb7-20251231 (build GPL do WinGet/yt-dlp), libx264 disponível                                                                  |
| Acessórios          | Nenhum tweak de afinidade, prioridade ou energia; máquina de mesa em uso normal                                                                 |

## Observações

- A app original é Tauri 2 + React/TypeScript; o núcleo (`src/core`) é portável e foi
  medido em Node v26.7.0 com `@napi-rs/canvas` (Skia) no lugar do canvas do WebView2.
- A escala de 100 % e o monitor de 120 Hz só importam para as medidas de janela que
  ficaram pendentes manuais.
- O `ffmpeg` do PATH foi usado apenas para gerar o clipe curto do corpus.
