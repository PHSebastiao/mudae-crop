/**
 * Isolated memory probe for the GIF corpus, run in a fresh process so the RSS
 * delta is not polluted by the benchmark's earlier decodes and exports.
 *
 * Run: NODE_OPTIONS=--expose-gc npx vite-node bench/memory-probe.ts
 */
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createCanvas } from '@napi-rs/canvas';
import { decodeGif } from '../src/core/gif';

const benchDir = dirname(fileURLToPath(import.meta.url));
const corpusDir = join(benchDir, 'corpus');
const name = 'gif-card-450x700-150f.gif';
const bytes = new Uint8Array(readFileSync(join(corpusDir, name)));

const gc = (globalThis as { gc?: () => void }).gc;
function collect(): void {
  gc?.();
}
function round(value: number, digits = 2): number {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}
function snapshot(): { rssMiB: number; heapUsedMiB: number; arrayBuffersMiB: number } {
  const memory = process.memoryUsage();
  return {
    rssMiB: round(memory.rss / 1024 / 1024),
    heapUsedMiB: round(memory.heapUsed / 1024 / 1024),
    arrayBuffersMiB: round(memory.arrayBuffers / 1024 / 1024),
  };
}

collect();
const baseline = snapshot();

let decoded: ReturnType<typeof decodeGif> | null = decodeGif(bytes);
const afterDecode = snapshot();
const rawFrameBytes = decoded.frames.length * decoded.width * decoded.height * 4;

decoded = null;
collect();
const afterDecodeDrop = snapshot();

const compositeStart = performance.now();
function composite() {
  const source = decodeGif(bytes);
  const frames = source.frames.map((frame) => {
    const canvas = createCanvas(source.width, source.height);
    const context = canvas.getContext('2d');
    const image = context.createImageData(source.width, source.height);
    image.data.set(frame.pixels);
    context.putImageData(image, 0, 0);
    return { image: canvas, delayMs: frame.delayMs };
  });
  return { width: source.width, height: source.height, frames, loopCount: source.loopCount };
}
const composited = composite();
const compositeMs = performance.now() - compositeStart;
collect();
const afterCanvases = snapshot();

console.log(
  JSON.stringify({
    name,
    gcAvailable: Boolean(gc),
    baseline,
    afterDecode,
    afterDecodeDrop,
    afterCanvases,
    decodeRssDeltaMiB: round(afterDecode.rssMiB - baseline.rssMiB),
    decodeHeapDeltaMiB: round(afterDecode.heapUsedMiB - baseline.heapUsedMiB),
    framesRssDeltaMiB: round(afterCanvases.rssMiB - baseline.rssMiB),
    rawFrameBytes,
    rawFrameMiB: round(rawFrameBytes / 1024 / 1024),
    frames: composited.frames.length,
    compositeMs: round(compositeMs),
  }),
);
