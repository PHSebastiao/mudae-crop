#!/usr/bin/env node
// Exporta o corpus inteiro pelo caminho de arquivo real da issue #48
// (subcomando `export-corpus` do CLI): cada PNG/JPG/GIF sai em Nativo,
// Carta 1x e Carta 2x, com estimativa (exata ou ~) e o tamanho real relido
// do disco. Rode a partir de qualquer pasta:
//
//   node bench/export-corpus.mjs <exe> [corpus-dir] [out-dir]
//
// Sem out-dir, usa um temporário do sistema e o remove no fim (as linhas
// com caminho ficam no log). Sai com o código do CLI (1 se algo falhou).
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const defaultBin = process.platform === 'win32' ? 'mudae_crop.exe' : 'mudae_crop';
const bin = resolve(process.argv[2] ?? defaultBin);
const corpusDir = resolve(process.argv[3] ?? join(root, 'bench', 'corpus'));
const ownOut = process.argv[4] === undefined;
const outDir = ownOut ? mkdtempSync(join(tmpdir(), 'mudae_crop-export-')) : resolve(process.argv[4]);

const result = spawnSync(bin, ['export-corpus', corpusDir, outDir], { stdio: 'inherit' });
if (ownOut) rmSync(outDir, { recursive: true, force: true });
process.exit(result.status ?? 1);
