# Brejelinha — guia do agente

Reescrita do [mudae-crop](https://github.com/PHSebastiao/mudae-crop) em [Blood](https://blood-lang.org) para Windows e Linux. Este arquivo acompanha o checkout: todo agente (você) o recebe ao abrir a árvore. As regras abaixo foram todas pagas com incidentes reais de CI — leia antes de tocar em qualquer coisa.

Se a árvore à sua frente tem `package.json`, `src/` e `src-tauri/`, você está na `master` (o app original Tauri, congelado como referência) — nada deste guia se aplica lá.

## Mapa do repositório

- `master` — o app ORIGINAL (Tauri/React/TS), congelado como referência e baseline. **Nunca recebe push.**
- `blood-rewrite` — o projeto novo. Todo trabalho acontece em branches filhas que o orquestrador mescla aqui.
- `packages/*` — os oito pacotes da spec (seção 4 da issue #27):
  - `brejelinha` — o app: entry único (sem argumentos abre a janela; `render <args>` é o CLI), telas, tema, fila, i18n;
  - `core` — Doc, proporções (M1), modos de escala (M2), geometria com gesto (M3/M5), histórico, nomes, settings, limites — **caps: nenhuma; nada de relógio, disco ou rede: injete** (moldes: `DateParts`, `SettingsIo`, `SourceDepot`);
  - `pixels` — render (Lanczos/bicúbica/LOD), nitidez, borda, paleta — caps: `.Scheduler`;
  - `anim`, `gif`, `net`, `chest` — reservados para as etapas 3 e 5 do PLANO;
  - `os` — serviços do sistema; o único lugar com C (`native/`).
- `packages/ui/` — cópia LOCAL reduzida do pkg/ui v0.0.19 que o app compila. **Não dependa do `ui` externo.** Patches no pkg/ui do fonte do Blood precisam ser dobrados aqui também (o pkg/ui compila junto com o app).
- `toolchain/blood/` — pin do compilador em `versions.env` (v0.0.19 @ `0154c82c`), scripts de build Windows/Linux (bootstrap do seed com ponto fixo) e `patches/` (série local, com README de rebase).
- `tools/g2..g4/` — harnesses descartáveis dos portões (janela, upload por quadro, arrastar). Referência de como instrumentar.
- `bench/` — corpus de teste (gerado, licença livre, com `manifest.json`), medidas do original e `verify-corpus.mjs`.
- `ci/bench-compare.sh` — o guard de desempenho do CI (compare com a revisão anterior; piso de ruído de 100 µs).

## Onde está a verdade

- **Spec completa: issue #27** (o comentário dela tem o PLANO com as etapas 0–7).
- **Tickets: sub-issues de #27**, com dependências nativas `blocked_by`. Só trabalhe num ticket cujos blockers estão fechados (fronteira). Leia a SUA issue e a #27 antes de começar.
- Metas de desempenho: seção 15 da spec (o baseline medido do original está na issue #34).

## Regras de ouro (cada uma custou um CI vermelho)

1. **Dois compiladores, um commit.** O CI roda Linux e Windows com artefatos do MESMO run — o run id vigente está no default de `.github/workflows/ci.yml`. Para compilar local:
   `gh run download <run-id> --repo PHSebastiao/mudae-crop -n blood-windows-x86_64 -D <pasta>` (e `-n blood-linux-x86_64` para o Linux). Precisa passar nos dois, sempre.
2. **No WSL, nunca `/mnt/c`.** A árvore Windows tem CRLF e quebra scripts/sources. Dentro do WSL, faça `git clone` limpo da sua branch. Use clang 20+ (o 19 tem bug de linker TLS com o Blood).
3. **Sem função livre com o nome de um método no mesmo namespace.** O compilador pode resolver o nome errado — foi o incidente `render` vs `Active.render`. Se colidir, renomeie a função livre.
4. **Chave de i18n nova = seis catálogos + enum + contagens.** `packages/brejelinha/i18n`: enum `Key`, os seis `messages_*.blood`, e as duas asserções de contagem em `i18n_tests.blood`. A compilação falha se faltar — é o desenho. Em trabalho paralelo, acrescente suas chaves em **bloco delimitado no fim** (molde: o bloco `// --- limites e nomes (issue #41) ---` e o mapa em `limits_map.blood`).
5. **Core nunca depende do app.** O `Key` de idioma mora no pacote app; o core carrega códigos de erro próprios e o mapeamento código→chave vive no app.
6. **Bench determinístico.** O retorno de `bench_*` não pode depender do número de iterações (a calibração do Bencher varia com máquina e carga). Consuma no laço via `.black_box()` e devolva o hash do quadro final ou uma constante (molde: `packages/pixels/bench.blood`).
7. **Território por ticket.** Tickets em paralelo têm donos: não edite os arquivos do outro; prefira módulo novo a mexer no pipeline alheio. O orquestrador resolve os merges.
8. **Push só na sua branch.** Nunca `master`, nunca `blood-rewrite`. Sem PR. Comente a evidência (números, decisões, ressalvas) na SUA issue — **não a feche**; o orquestrador revisa e fecha.
9. **Faça o trabalho até o fim.** Não encerre o turno no meio de uma validação; se uma pipeline/CI estiver correndo, acompanhe até o veredito e itere sobre falhas antes de reportar.

## Comandos do dia a dia

```bash
blood pkg fetch                                # dependências do package.lock (antes de check/test)
blood check && blood test && blood lint        # o trio que o CI exige
node bench/verify-corpus.mjs <exe-do-cli>      # confere o CLI contra o corpus
gh run watch <run-id> --exit-status            # acompanhar pipeline
```

## Convenções

- Identificadores em inglês; comentários e docs em pt-BR; issues e relatórios em pt-BR.
- Testes de propriedade com `std.Tape`/`verify.property`; verificação de modelo com `verify.spec` quando couber (molde: `packages/core/history_tests.blood`).
- Imagens de referência em `packages/pixels/testdata/` com README do método e tolerância declarada (molde: `testdata/ref/`).
- Erros de usuário são chaves de i18n, nunca texto cru (regra 5).
