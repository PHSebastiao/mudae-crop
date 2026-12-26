# Pacote do Windows (issue #68)

Gera os pacotes Windows do Mudae Crop — zip portátil e instalador NSIS —
em duas variantes:

| Variante | Conteúdo | Para quem |
|---|---|---|
| `basic` | `mudae_crop.exe` + waifu2x (executável, DLL e modelos) | quem não usa vídeo, ou tem ffmpeg próprio |
| `full` | tudo do basic + `ffmpeg.exe`/`ffprobe.exe` LGPL | instalação completa |

O waifu2x vai nas **duas** (ticket #68); o ffmpeg LGPL só no completo
(spec §18). Sem ffmpeg, a origem de vídeo fica desligada e o resto do
app segue (§13). Não há variante sem waifu2x: "sem auxiliares" no
critério do ticket é a variante sem o ffmpeg.

## Como gerar (GitHub Actions, runner Windows)

Só `workflow_dispatch` — aba Actions → "Pacote Windows (issue #68)" →
Run workflow, com a versão (a mesma `VERSION` de
`packages/mudae_crop/main.blood`; divergência falha o empacotamento) e
o run do compilador pinado. O workflow:

1. baixa e verifica o `blood.exe` do artefato `blood-windows-x86_64`
   (run 51462803539, BUILD-INFO + SHA-256);
2. roda `blood check/test/lint` e compila o `mudae_crop.exe`
   (smoke `--version` + `bench/verify-corpus.mjs`);
3. instala o NSIS via choco e roda `packaging/package-windows.ps1`;
4. fumaça: extrai o zip basic (conteúdo + `--version`) e instala o
   setup full em silêncio (`/S`), confere a árvore instalada, roda o
   exe e desinstala em silêncio;
5. instala a 0.4.1 original, passa por cima com o setup novo e confere a
   migração (`packaging/test-migration.ps1`);
6. assina o setup full e escreve o `latest.json` (ver abaixo);
7. publica um artefato do run com os 4 pacotes, `SHA256SUMS.txt`, o
   `.sig` e o `latest.json`.

Quem roda local com um `mudae_crop.exe` em mãos pode chamar o script
direto (PowerShell, a partir da raiz, com arquivos em LF):

```powershell
./packaging/package-windows.ps1 -ExePath <mudae_crop.exe> `
  -Version 1.0.0 -OutDir <saída> -WorkDir <trabalho> `
  -BloodVersion <v> -BloodCommit <c> -GitSha <sha> -RunId <id>
```

## Auxiliares e SHA-256 fixado

Os binários de terceiros entram **pinados** em `auxiliaries.json`
(URL versionada + SHA-256 do zip e de cada executável):

- **waifu2x-ncnn-vulkan 20250915** (Windows), release imutável do
  upstream; zip `7425be94…`, exe `7ef2efc4…`. Licença MIT.
- **ffmpeg n8.1.4-43-gfc652537fd win64-lgpl** do autobuild datado
  `autobuild-2026-12-23-12-40` do FFmpeg-Builds (o tag `latest` é
  rolante e quebraria o pino; o autobuild datado é o endereço estável).
  Zip `9669430b…` (o mesmo do `checksums.sha256` que o upstream publica
  nessa release), `ffmpeg.exe` `83198913…`, `ffprobe.exe` `d5295fbf…`.
  Build **LGPLv3**, sem partes GPL — por isso não é o build do Gyan.dev
  (GPL). Licença em `licenses/ffmpeg-LGPLv3.txt` dentro do pacote.

Conferência em três tempos:

1. **Empacotamento** — o script baixa, confere o SHA-256 do zip contra
   `auxiliaries.json`, extrai e confere de novo cada executável.
2. **Cruzada** — o script confere que os três hashes dos executáveis
   estão compilados em `packages/os/auxiliary.blood`; os dois lugares
   divergindo, o pacote não sai.
3. **Execução** — o app (`auxiliary.blood` + SHA-256 puro em
   `sha256.blood`) confere o SHA-256 da cópia **empacotada** (caminho
   dentro da pasta do app) antes de rodá-la: waifu2x divergente é
   pulado com falha nomeada no `Upscaler.Live`; ffmpeg/ffprobe
   divergentes são ignorados na resolução e o app cai para o PATH.
   Um auxiliar instalado pela pessoa no PATH nunca é conferido contra
   pino nosso — não é o binário do pacote.

### Como trocar a versão de um auxiliar

1. Baixe o zip da nova versão e calcule os SHA-256 (zip e executáveis).
2. Atualize `packaging/auxiliaries.json`,
   `packages/os/auxiliary.blood` (constantes `*_EXE_SHA256`) e os
   valores citados neste README e em `licenses/THIRD-PARTY-NOTICES.txt`
   (gerado pelo script a partir do JSON na hora de empacotar).
3. Rode `blood test` (os vetores de SHA-256 e o formato dos pinos têm
   teste) e dispare o workflow de pacote.

## Licenças no pacote

Cada pacote traz `licenses/` com `THIRD-PARTY-NOTICES.txt` (gerado dos
pinos), o `LICENSE` MIT do waifu2x e, só no full, o `LICENSE.txt`
LGPLv3 do ffmpeg. O instalador mostra os avisos na página de licença.

## Aviso de versão nova (S4, spec §14)

Decisão da spec: a v1 **só avisa e abre a página da release** — nada de
baixar ou instalar sozinho (a criptografia do Blood não foi auditada).
A implementação (`packages/mudae_crop/update.blood` + seção
Atualizações nas Configurações):

- **Manual:** a checagem só roda quando a pessoa aperta o botão nas
  Configurações — é esse clique que permite o uso da rede (§14). Sem
  clique, nenhuma requisição de atualização sai.
- **De onde:** o endpoint público `releases/latest` da API do GitHub do
  projeto (sem servidor próprio; a spec não exige um). O corpo é lido
  pela camada `net` com teto de 1 MiB; só o `tag_name` é aproveitado.
- **O que abre:** a página da release
  (`/releases/tag/v<versão>`) no navegador, via `Shelf.open_link`
  (portal/`xdg-open` no Linux, shell no Windows). A URL é montada da
  nossa constante + versão — nada do corpo da resposta vira URL.
- **Pular:** grava a versão em `skipped_update_version` (já persistido
  pelo core); o botão manual continua reavisando.

O número comparado é o `tag_name` (`vX.Y.Z`) contra o `VERSION` compilado.

## Quem vem da 0.4.1 (app original)

A 0.4.1 consulta `releases/latest/download/latest.json` ao abrir e só
aceita arquivo assinado com a chave do atualizador dela. Por isso **toda
release marcada como Latest precisa levar o `latest.json` e o `.sig`** do
artefato, enquanto houver quem use a 0.4.1; sem eles a busca dela falha.

- `update-manifest.mjs` confere a assinatura contra a chave pública da
  0.4.1 antes de escrever o manifesto.
- As duas entradas (instalado e portátil) apontam para o instalador full.
  O portátil antigo troca o próprio `.exe` pelo arquivo baixado e o abre:
  a pessoa cai no instalador, e o executável antigo fica ao lado como `.old`.
- O instalador oferece remover o app antigo. O app novo, sem
  `settings.json` próprio, importa preferências, histórico e token de
  `%LOCALAPPDATA%\Mudae Crop` (`import_legacy_config`), sem alterar os
  arquivos antigos.

## Verificação manual pendente (máquina limpa)

O CI fumaça extrai/instala no runner, mas o critério "instala, abre e
exporta numa máquina limpa de Windows" pede uma máquina sem toolchain
nenhum. Roteiro curto para quem for conferir:

1. Numa VM Windows 10/11 limpa (x86-64 com AVX2), instalar o setup
   (basic ou full) — sem pedir administrador — e abrir pelo atalho.
2. Abrir uma imagem, enquadrar e **exportar um PNG**; conferir o
   arquivo.
3. Ligar o waifu2x e exportar de novo (exercita o auxiliar empacotado e
   a conferência de SHA-256); no full, abrir um MP4 (ffmpeg empacotado).
4. Nas Configurações, apertar "Verificar atualizações": com rede, deve
   dizer "atualizado" ou anunciar versão e abrir a página da release
   no navegador — sem baixar/instalar nada sozinho.
5. Desinstalar pelo item do Painel de Controle e conferir que a pasta
   `%LOCALAPPDATA%\Programs\Mudae Crop` sumiu.

## Layout do pacote

```
mudae_crop.exe
waifu2x-ncnn-vulkan.exe   (+ vcomp140.dll, models-cunet/, models-upconv_7_*/)
ffmpeg.exe  ffprobe.exe   (só na variante full)
README.txt  BUILD-INFO.json
licenses/THIRD-PARTY-NOTICES.txt, waifu2x-ncnn-vulkan-MIT.txt [, ffmpeg-LGPLv3.txt]
```
