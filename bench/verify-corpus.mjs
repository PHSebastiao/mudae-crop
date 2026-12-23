#!/usr/bin/env node
// Runs the built brejelinha CLI over bench/corpus and checks the PNG IHDR
// dimensions of every output. Run from anywhere:
//   node bench/verify-corpus.mjs ./path/to/brejelinha[.exe]
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const defaultBin = process.platform === 'win32' ? 'brejelinha.exe' : 'brejelinha';
const bin = resolve(process.argv[2] ?? defaultBin);
const corpus = (name) => join(root, 'bench', 'corpus', name);
const outDir = mkdtempSync(join(tmpdir(), 'brejelinha-corpus-'));

const cases = [
  // Each corpus PNG at its own M1 ratio, M2 Fit, native size.
  ['png-9x14-portrait-450x700.png', ['--ratio', '9:14', '--mode', 'fit'], 450, 700],
  ['png-14x9-landscape-700x450.png', ['--ratio', '14:9', '--mode', 'fit'], 700, 450],
  ['png-4x5-portrait-800x1000.png', ['--ratio', '4:5', '--mode', 'fit'], 800, 1000],
  ['png-3x4-portrait-900x1200.png', ['--ratio', '3:4', '--mode', 'fit'], 900, 1200],
  ['png-2x3-portrait-1000x1500.png', ['--ratio', '2:3', '--mode', 'fit'], 1000, 1500],
  ['png-1x1-square-800x800.png', ['--ratio', '1:1', '--mode', 'fit'], 800, 800],
  ['png-16x9-landscape-1920x1080.png', ['--ratio', '16:9', '--mode', 'fit'], 1920, 1080],
  ['png-21x9-wide-1680x720.png', ['--ratio', '21:9', '--mode', 'fit'], 1680, 720],
  ['png-alpha-square-512x512.png', ['--ratio', '1:1', '--mode', 'fit'], 512, 512],

  // Four M2 modes on the square alpha PNG with a 16:9 frame.
  ['png-alpha-square-512x512.png', ['--ratio', '16:9', '--mode', 'fit'], 512, 288],
  ['png-alpha-square-512x512.png', ['--ratio', '16:9', '--mode', 'pad'], 910, 512],
  ['png-alpha-square-512x512.png', ['--ratio', '16:9', '--mode', 'full-width'], 512, 288],
  ['png-alpha-square-512x512.png', ['--ratio', '16:9', '--mode', 'full-height'], 910, 512],

  // Invert, custom ratio, card sizes, custom output and pad colour.
  ['png-9x14-portrait-450x700.png', ['--ratio', '9:14', '--invert', '--mode', 'fit'], 450, 289],
  ['png-9x14-portrait-450x700.png', ['--ratio', '5:7', '--mode', 'fit'], 450, 630],
  ['png-1x1-square-800x800.png', ['--ratio', '9:14', '--mode', 'pad'], 800, 1244],
  ['png-1x1-square-800x800.png', ['--ratio', '9:14', '--mode', 'pad', '--out', 'card1'], 225, 350],
  ['png-1x1-square-800x800.png', ['--ratio', '9:14', '--mode', 'pad', '--out', 'card2'], 450, 700],
  ['png-1x1-square-800x800.png', ['--ratio', '16:9', '--mode', 'fit', '--out', '300x200'], 300, 200],
  ['png-1x1-square-800x800.png', ['--ratio', '9:14', '--mode', 'pad', '--pad', '102030'], 800, 1244],

  // Other still decoders exercised through the same image package path.
  ['jpeg-12mp-4000x3000.jpg', ['--ratio', '9:14', '--mode', 'fit'], 1929, 3000],
  ['gif-card-450x700-150f.gif', ['--ratio', '9:14', '--mode', 'fit'], 450, 700],
];

function pngSize(path) {
  const bytes = readFileSync(path);
  if (bytes.length < 24 || bytes.toString('hex', 0, 8) !== '89504e470d0a1a0a') {
    throw new Error(`not a PNG: ${path}`);
  }
  return [bytes.readUInt32BE(16), bytes.readUInt32BE(20)];
}

let passed = 0;
let failed = 0;
try {
  for (let i = 0; i < cases.length; i += 1) {
    const [input, args, wantW, wantH] = cases[i];
    const output = join(outDir, `case-${String(i).padStart(2, '0')}.png`);
    try {
      execFileSync(bin, ['render', corpus(input), output, ...args], { stdio: 'pipe' });
      const [w, h] = pngSize(output);
      if (w !== wantW || h !== wantH) {
        throw new Error(`expected ${wantW}x${wantH}, got ${w}x${h}`);
      }
      passed += 1;
      console.log(`ok   ${input} ${args.join(' ')} -> ${w}x${h}`);
    } catch (err) {
      failed += 1;
      console.error(`FAIL ${input} ${args.join(' ')}: ${err.message}`);
    }
  }
} finally {
  rmSync(outDir, { recursive: true, force: true });
}
console.log(`\n${passed}/${cases.length} CLI corpus cases passed (${failed} failed)`);
if (failed > 0) process.exit(1);
