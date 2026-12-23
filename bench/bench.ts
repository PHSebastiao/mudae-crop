/**
 * Measures the original (master 0.4.1, commit 8717dc7) wherever Node can reach
 * the same core code the window runs. Windows-only steps (opening the window,
 * WebView2's renderer and gifsicle's browser worker) are listed as pending
 * manual in the result.
 *
 * Run: npx vite-node bench/bench.ts
 */
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { availableParallelism, cpus, platform, release, tmpdir, totalmem } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';
import { createCanvas, loadImage } from '@napi-rs/canvas';
import { Worker } from 'node:worker_threads';
import { makeDoc, pngSize, testExportAdapter } from '../tests/helpers';
import { decodeGif, type EncodedGifFrame, type GifEncodeFrame } from '../src/core/gif';
import { detectFormat, loadSource } from '../src/core/import';
import { renderFrame, type RenderContext } from '../src/core/render';
import { renderGif, renderPng, type GifFrameEncoder, type ExportAdapter } from '../src/core/export';
import {
  withTrim,
  withTrimEnabled,
  type AnimationFrame,
  type DocumentState,
  type Source,
} from '../src/core/document';

const benchDir = dirname(fileURLToPath(import.meta.url));
const corpusDir = join(benchDir, 'corpus');

interface CorpusEntry {
  readonly name: string;
  readonly bytes: number;
  readonly sha256?: string;
  readonly kind: 'png' | 'jpeg' | 'gif' | 'video';
  readonly width?: number;
  readonly height?: number;
  readonly frames?: number;
  readonly delayMs?: number;
  readonly transparent?: boolean;
  readonly status?: string;
  readonly reason?: string;
}

interface CorpusManifest {
  readonly files: readonly CorpusEntry[];
}

const manifest = JSON.parse(
  readFileSync(join(corpusDir, 'manifest.json'), 'utf8'),
) as CorpusManifest;

const gc = (globalThis as { gc?: () => void }).gc;
function collect(): void {
  gc?.();
}

function round(value: number, digits = 3): number {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}

function summarize(samples: readonly number[]): {
  medianMs: number;
  minMs: number;
  maxMs: number;
  meanMs: number;
  samplesMs: number[];
} {
  const sorted = [...samples].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  const median =
    sorted.length % 2 === 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle];
  const mean = samples.reduce((total, value) => total + value, 0) / samples.length;
  return {
    medianMs: round(median),
    minMs: round(sorted[0]),
    maxMs: round(sorted[sorted.length - 1]),
    meanMs: round(mean),
    samplesMs: samples.map((value) => round(value)),
  };
}

async function measureAsync<T>(
  run: () => Promise<T>,
  warmup: number,
  iterations: number,
): Promise<{ result: T; timing: ReturnType<typeof summarize> }> {
  for (let index = 0; index < warmup; index += 1) await run();
  const samples: number[] = [];
  let result!: T;
  for (let index = 0; index < iterations; index += 1) {
    const started = performance.now();
    result = await run();
    samples.push(performance.now() - started);
  }
  return { result, timing: summarize(samples) };
}

function measureSync<T>(
  run: () => T,
  warmup: number,
  iterations: number,
): { result: T; timing: ReturnType<typeof summarize> } {
  for (let index = 0; index < warmup; index += 1) run();
  const samples: number[] = [];
  let result!: T;
  for (let index = 0; index < iterations; index += 1) {
    const started = performance.now();
    result = run();
    samples.push(performance.now() - started);
  }
  return { result, timing: summarize(samples) };
}

function memorySnapshot(): {
  rssMiB: number;
  heapUsedMiB: number;
  arrayBuffersMiB: number;
} {
  const memory = process.memoryUsage();
  return {
    rssMiB: round(memory.rss / 1024 / 1024, 2),
    heapUsedMiB: round(memory.heapUsed / 1024 / 1024, 2),
    arrayBuffersMiB: round(memory.arrayBuffers / 1024 / 1024, 2),
  };
}

const corpusBytes = new Map<string, Uint8Array>();
function bytesOf(name: string): Uint8Array {
  const cached = corpusBytes.get(name);
  if (cached) return cached;
  const bytes = new Uint8Array(readFileSync(join(corpusDir, name)));
  corpusBytes.set(name, bytes);
  return bytes;
}

async function decodeStill(bytes: Uint8Array): Promise<{
  image: unknown;
  width: number;
  height: number;
}> {
  const image = await loadImage(bytes);
  return { image, width: image.width, height: image.height };
}

async function sourceOf(name: string): Promise<Source> {
  const bytes = bytesOf(name);
  return loadSource({ name, path: join(corpusDir, name), bytes }, async (data) => {
    const decoded = await decodeStill(data);
    return {
      image: decoded.image as unknown as CanvasImageSource,
      width: decoded.width,
      height: decoded.height,
    };
  });
}

function decodeGifForNode(bytes: Uint8Array): {
  width: number;
  height: number;
  frames: AnimationFrame[];
  loopCount: number | null;
} {
  const decoded = decodeGif(bytes);
  const frames: AnimationFrame[] = decoded.frames.map((frame) => {
    const canvas = createCanvas(decoded.width, decoded.height);
    const context = canvas.getContext('2d');
    const image = context.createImageData(decoded.width, decoded.height);
    image.data.set(frame.pixels);
    context.putImageData(image, 0, 0);
    return {
      image: canvas as unknown as CanvasImageSource,
      delayMs: frame.delayMs,
    };
  });
  return { width: decoded.width, height: decoded.height, frames, loopCount: decoded.loopCount };
}

function gifSourceFromDecoded(
  name: string,
  bytes: Uint8Array,
  decoded: ReturnType<typeof decodeGifForNode>,
): Source {
  return {
    name,
    path: join(corpusDir, name),
    width: decoded.width,
    height: decoded.height,
    format: 'gif',
    bytes: bytes.length,
    image: decoded.frames[0].image,
    animation: { frames: decoded.frames, loopCount: decoded.loopCount },
  };
}

class WorkerGifEncoder implements GifFrameEncoder {
  private readonly workers: Worker[] = [];
  private readonly idle: number[] = [];
  private readonly queue: Array<{
    pixels: Uint8ClampedArray;
    resolve: (frame: EncodedGifFrame) => void;
    reject: (reason: unknown) => void;
  }> = [];
  private readonly jobs = new Map<
    number,
    {
      slot: number;
      resolve: (frame: EncodedGifFrame) => void;
      reject: (reason: unknown) => void;
    }
  >();
  private nextId = 1;

  constructor(workerPath: string, size: number) {
    for (let slot = 0; slot < size; slot += 1) {
      const worker = new Worker(workerPath);
      worker.on('message', (message) => this.onMessage(slot, message));
      worker.on('error', (error) => this.onError(error));
      worker.on('exit', (code) => {
        if (code !== 0) this.onError(new Error(`gif worker exited with code ${code}`));
      });
      this.workers.push(worker);
      this.idle.push(slot);
    }
  }

  encode(frame: GifEncodeFrame): Promise<EncodedGifFrame> {
    return new Promise((resolve, reject) => {
      // The worker owns its copy, exactly as the app's GifWorkerPool does.
      const pixels = new Uint8ClampedArray(frame.pixels);
      this.queue.push({ pixels, resolve, reject });
      this.pump();
    });
  }

  private pump(): void {
    while (this.idle.length > 0 && this.queue.length > 0) {
      const slot = this.idle.pop() as number;
      const job = this.queue.shift() as (typeof this.queue)[number];
      const id = this.nextId;
      this.nextId += 1;
      this.jobs.set(id, { slot, resolve: job.resolve, reject: job.reject });
      this.workers[slot].postMessage({ id, pixels: job.pixels }, [job.pixels.buffer]);
    }
  }

  private onMessage(
    slot: number,
    message: {
      id: number;
      ok: boolean;
      palette?: EncodedGifFrame['palette'];
      transparentIndex?: number | null;
      minCodeSize?: number;
      data?: Uint8Array;
      pixels?: number;
      error?: string;
    },
  ): void {
    const job = this.jobs.get(message.id);
    if (!job) return;
    this.jobs.delete(message.id);
    this.idle.push(slot);
    if (!message.ok) {
      job.reject(new Error(message.error ?? 'gif worker failed'));
    } else {
      job.resolve({
        palette: message.palette ?? [],
        transparentIndex: message.transparentIndex ?? null,
        minCodeSize: message.minCodeSize ?? 2,
        data: message.data ?? new Uint8Array(0),
        pixels: message.pixels ?? 0,
      });
    }
    this.pump();
  }

  private onError(error: unknown): void {
    for (const job of this.jobs.values()) job.reject(error);
    this.jobs.clear();
  }

  async close(): Promise<void> {
    await Promise.all(this.workers.map((worker) => worker.terminate()));
  }
}

function sameBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let index = 0; index < a.length; index += 1) {
    if (a[index] !== b[index]) return false;
  }
  return true;
}

async function main(): Promise<void> {
  const logger = console.log;
  const startedAt = new Date().toISOString();
  const initialMemory = memorySnapshot();
  const results: Record<string, unknown> = {};

  // --- Corpus still decoding -------------------------------------------------
  logger('\n== Still decoding (Node canvas, @napi-rs/canvas) ==');
  const stillRows: Array<Record<string, unknown>> = [];
  for (const entry of manifest.files) {
    if (entry.kind !== 'png' && entry.kind !== 'jpeg') continue;
    const bytes = bytesOf(entry.name);
    const path = join(corpusDir, entry.name);
    const decodeRuns = entry.kind === 'jpeg' ? 5 : 5;
    const decode = await measureAsync(() => decodeStill(bytes), 1, decodeRuns);
    const importRun = async () => {
      const fileBytes = new Uint8Array(readFileSync(path));
      const format = detectFormat(fileBytes);
      if (!format) throw new Error(`unrecognised ${entry.name}`);
      return loadSource({ name: entry.name, path, bytes: fileBytes }, async (data) => {
        const decoded = await decodeStill(data);
        return {
          image: decoded.image as unknown as CanvasImageSource,
          width: decoded.width,
          height: decoded.height,
        };
      });
    };
    const importTiming = await measureAsync(importRun, 1, 3);
    const row = {
      name: entry.name,
      kind: entry.kind,
      width: entry.width,
      height: entry.height,
      bytes: entry.bytes,
      decode: decode.timing,
      importWithNodeCanvas: importTiming.timing,
    };
    stillRows.push(row);
    logger(
      `${entry.name}: decode ${decode.timing.medianMs} ms (median), import ${importTiming.timing.medianMs} ms`,
    );
  }

  // --- Resources opened once for the following measurements ------------------
  const jpegSource = await sourceOf('jpeg-12mp-4000x3000.jpg');
  const cardSource = await sourceOf('png-9x14-portrait-450x700.png');
  const gifEntry = manifest.files.find((entry) => entry.kind === 'gif') as CorpusEntry;
  const gifBytes = bytesOf(gifEntry.name);

  // --- GIF decode + browser-like frame compositing ---------------------------
  logger('\n== GIF corpus decode ==');
  const gifDecode = await measureAsync(() => decodeGif(gifBytes), 1, 3);
  collect();
  const memoryBeforeGif = memorySnapshot();
  const gifDecoded = measureSync(() => decodeGifForNode(gifBytes), 0, 1).result;
  const memoryAfterGifDecode = memorySnapshot();
  const gifDecodeOnly = decodeGif(gifBytes);
  const rawFrameBytes =
    gifDecodeOnly.frames.length * gifDecodeOnly.width * gifDecodeOnly.height * 4;
  const gifSource = gifSourceFromDecoded(gifEntry.name, gifBytes, gifDecoded);
  logger(
    `${gifEntry.name}: decodeGif ${gifDecode.timing.medianMs} ms; frame conversion included; ` +
      `${gifDecoded.frames.length} frames, raw RGBA ${(rawFrameBytes / 1024 / 1024).toFixed(1)} MiB`,
  );

  // --- renderFrame -----------------------------------------------------------
  logger('\n== renderFrame ==');
  function benchRender(source: Source, width: number, height: number, iterations = 60) {
    const doc = makeDoc(source);
    const canvas = createCanvas(width, height);
    const context = canvas.getContext('2d');
    return measureSync(
      () => {
        renderFrame(context as unknown as RenderContext, doc, {
          outputWidth: width,
          outputHeight: height,
        });
        return context.getImageData(0, 0, width, height).data.length;
      },
      10,
      iterations,
    ).timing;
  }
  const previewCard = benchRender(cardSource, 450, 700);
  const previewJpegCard = benchRender(jpegSource, 450, 700);
  const previewJpegHalfMp = benchRender(jpegSource, 567, 882);
  logger(`card PNG -> 450x700: ${previewCard.medianMs} ms`);
  logger(`JPEG 12MP -> 450x700: ${previewJpegCard.medianMs} ms`);
  logger(`JPEG 12MP -> 567x882 (~0.5 MP): ${previewJpegHalfMp.medianMs} ms`);

  // --- PNG export ------------------------------------------------------------
  logger('\n== PNG export (renderPng + PNG writer + CompressionStream deflate) ==');
  const jpegDoc = {
    ...makeDoc(jpegSource),
    resize: { width: 450, height: 700 },
  } satisfies DocumentState;
  const cardDoc = makeDoc(cardSource);
  const pngAdapter: ExportAdapter = testExportAdapter;
  const pngCard = await measureAsync(
    async () => {
      const bytes = await renderPng(cardDoc, pngAdapter);
      return bytes;
    },
    2,
    12,
  );
  const pngJpeg = await measureAsync(
    async () => {
      const bytes = await renderPng(jpegDoc, pngAdapter);
      return bytes;
    },
    2,
    12,
  );
  const cardSize = pngSize(pngCard.result);
  const jpegSize = pngSize(pngJpeg.result);
  logger(
    `card PNG -> PNG: ${pngCard.timing.medianMs} ms, ${pngCard.result.length} B, ${cardSize.width}x${cardSize.height}`,
  );
  logger(
    `JPEG 12MP -> PNG 450x700: ${pngJpeg.timing.medianMs} ms, ${pngJpeg.result.length} B, ${jpegSize.width}x${jpegSize.height}`,
  );

  // --- GIF export ------------------------------------------------------------
  logger('\n== GIF export (renderGif, Carta 2x 450x700) ==');
  const gifDoc = makeDoc(gifSource);
  const gifBaseWarmup = withTrimEnabled(withTrim(gifDoc, { start: 0, end: 2 }), true);
  await renderGif(gifBaseWarmup, testExportAdapter);
  collect();
  const memoryBeforeGifExport = memorySnapshot();

  const gifFullStart = performance.now();
  const gifFullBytes = await renderGif(gifDoc, testExportAdapter);
  const gifFullMs = performance.now() - gifFullStart;
  const gifFullDecoded = decodeGif(gifFullBytes);
  const gifFullFrames = gifFullDecoded.frames.length;

  const trim100Doc = withTrimEnabled(withTrim(gifDoc, { start: 0, end: 99 }), true);
  const gif100Start = performance.now();
  const gif100Bytes = await renderGif(trim100Doc, testExportAdapter);
  const gif100Ms = performance.now() - gif100Start;
  const gif100Frames = decodeGif(gif100Bytes).frames.length;

  logger(
    `main thread, ${gifDecoded.frames.length} frames: ${gifFullMs.toFixed(1)} ms, ${gifFullBytes.length} B, ${gifFullFrames} images`,
  );
  logger(
    `main thread, 100 frames: ${gif100Ms.toFixed(1)} ms, ${gif100Bytes.length} B, ${gif100Frames} images`,
  );

  // The app's pool uses one worker per core minus one, capped at four.
  const poolSize = Math.max(1, Math.min(4, availableParallelism() - 1));
  const tempDir = mkdtempSync(join(tmpdir(), 'mudae-crop-bench-'));
  const workerPath = join(tempDir, 'gif-worker.mjs');
  const workerBuild = await build({
    entryPoints: [join(benchDir, 'gif-worker.ts')],
    bundle: true,
    platform: 'node',
    format: 'esm',
    write: false,
    logLevel: 'silent',
  });
  writeFileSync(workerPath, workerBuild.outputFiles[0].text);
  const pool = new WorkerGifEncoder(workerPath, poolSize);
  const poolWarmupStart = performance.now();
  // Warm the workers and include their spawn in the reported warm-up figure.
  for (let index = 0; index < 3; index += 1) {
    await pool.encode({ pixels: new Uint8ClampedArray(450 * 700 * 4), delayMs: 40 });
  }
  await renderGif(gifBaseWarmup, testExportAdapter, { encoder: pool });
  const poolWarmupMs = performance.now() - poolWarmupStart;

  const poolFullStart = performance.now();
  const gifFullPoolBytes = await renderGif(gifDoc, testExportAdapter, { encoder: pool });
  const gifFullPoolMs = performance.now() - poolFullStart;

  const pool100Start = performance.now();
  const gif100PoolBytes = await renderGif(trim100Doc, testExportAdapter, { encoder: pool });
  const gif100PoolMs = performance.now() - pool100Start;
  await pool.close();
  rmSync(tempDir, { recursive: true, force: true });

  collect();
  const memoryAfterGifExport = memorySnapshot();
  logger(
    `${poolSize} worker threads, ${gifDecoded.frames.length} frames: ${gifFullPoolMs.toFixed(1)} ms, ${gifFullPoolBytes.length} B, same bytes as main=${sameBytes(gifFullBytes, gifFullPoolBytes)}`,
  );
  logger(
    `${poolSize} worker threads, 100 frames: ${gif100PoolMs.toFixed(1)} ms, ${gif100PoolBytes.length} B, same bytes as main=${sameBytes(gif100Bytes, gif100PoolBytes)}`,
  );
  logger(`worker pool warm-up incl. spawn: ${poolWarmupMs.toFixed(1)} ms`);

  // A fresh process gives a clean RSS delta for the decoded GIF corpus.
  let memoryProbe: Record<string, unknown> | null = null;
  const viteNodeCli = join(process.cwd(), 'node_modules', 'vite-node', 'vite-node.mjs');
  const probe = spawnSync(process.execPath, [viteNodeCli, join(benchDir, 'memory-probe.ts')], {
    encoding: 'utf8',
    env: {
      ...process.env,
      NODE_OPTIONS: `${process.env.NODE_OPTIONS ?? ''} --expose-gc`.trim(),
    },
    maxBuffer: 8 * 1024 * 1024,
  });
  if (probe.status === 0) {
    const lines = probe.stdout.trim().split(/\r?\n/);
    try {
      memoryProbe = JSON.parse(lines[lines.length - 1]) as Record<string, unknown>;
    } catch {
      memoryProbe = null;
    }
  }
  if (memoryProbe) {
    logger(
      `memory probe: RSS +${memoryProbe.decodeRssDeltaMiB} MiB for decodeGif, +${memoryProbe.framesRssDeltaMiB} MiB with canvases (raw RGBA ${memoryProbe.rawFrameMiB} MiB)`,
    );
  } else {
    logger(`memory probe unavailable: ${probe.stderr || probe.error}`);
  }

  results.machine = {
    platform: platform(),
    release: release(),
    arch: process.arch,
    cpu: cpus()[0]?.model ?? 'unknown',
    logicalCpus: availableParallelism(),
    totalMemBytes: totalmem(),
    node: process.version,
  };
  results.startedAt = startedAt;
  results.corpus = manifest.files;
  results.decode = {
    stills: stillRows,
    gif: {
      name: gifEntry.name,
      width: gifEntry.width,
      height: gifEntry.height,
      frames: gifEntry.frames,
      decodeGif: gifDecode.timing,
      rawFrameBytes,
      rawFrameMiB: round(rawFrameBytes / 1024 / 1024, 2),
      rawFrameMiB200: round(((rawFrameBytes / gifDecodeOnly.frames.length) * 200) / 1024 / 1024, 2),
      memoryBeforeGif,
      memoryAfterGif: memoryAfterGifDecode,
    },
  };
  results.render = {
    cardPng450x700: previewCard,
    jpeg12mp450x700: previewJpegCard,
    jpeg12mpHalfMp: previewJpegHalfMp,
  };
  results.pngExport = {
    cardPng: {
      ...pngCard.timing,
      bytes: pngCard.result.length,
      width: cardSize.width,
      height: cardSize.height,
    },
    jpeg12mp: {
      ...pngJpeg.timing,
      bytes: pngJpeg.result.length,
      width: jpegSize.width,
      height: jpegSize.height,
    },
  };
  results.gifExport = {
    corpusBytes: gifEntry.bytes,
    sourceFrames: gifDecoded.frames.length,
    mainThread150: {
      ms: round(gifFullMs),
      bytes: gifFullBytes.length,
      framesWritten: gifFullFrames,
    },
    mainThread100: {
      ms: round(gif100Ms),
      bytes: gif100Bytes.length,
      framesWritten: gif100Frames,
    },
    poolSize,
    workerWarmupMs: round(poolWarmupMs),
    workerPool150: {
      ms: round(gifFullPoolMs),
      bytes: gifFullPoolBytes.length,
      sameBytesAsMainThread: sameBytes(gifFullBytes, gifFullPoolBytes),
    },
    workerPool100: {
      ms: round(gif100PoolMs),
      bytes: gif100PoolBytes.length,
      sameBytesAsMainThread: sameBytes(gif100Bytes, gif100PoolBytes),
    },
    processRssBeforeGifExport: memoryBeforeGifExport,
    processRssAfterGifExport: memoryAfterGifExport,
  };
  results.memory = {
    processSession: {
      initial: initialMemory,
      afterGifDecode: memoryAfterGifDecode,
      afterGifExport: memoryAfterGifExport,
    },
    cleanGifProbe: memoryProbe,
  };
  results.pendingManual = [
    {
      measure: 'Abrir até o primeiro quadro (Windows)',
      target: '200 ms',
      status: 'pendente, manual',
      how: 'marcação no início e no primeiro present com a janela Tauri 0.4.1 aberta',
    },
    {
      measure: 'Memória com prancheta vazia',
      target: '80 MB',
      status: 'pendente, manual',
      how: 'contador do sistema com a janela aberta (WebView2)',
    },
    {
      measure: 'Memória com 20 blocos e um GIF de 200 quadros',
      target: '600 MB',
      status: 'pendente, manual',
      how: 'contador do sistema com 20 blocos carregados; a memória só dos quadros RGBA do corpus é relatada abaixo',
    },
    {
      measure: 'CPU parado, sem reprodução',
      target: '0 quadros desenhados',
      status: 'pendente, manual',
      how: 'contador do pkg/ui',
    },
    {
      measure: 'Ponteiro até a tela durante o gesto',
      target: '1 quadro a 60 Hz',
      status: 'pendente, manual',
      how: 'registro de tempo por evento na janela',
    },
    {
      measure: 'Enviar textura 450×700',
      target: '2 ms',
      status: 'pendente (Portão G3 / WebView2)',
      how: 'mede-se na implementação em Blood; o original desenha em canvas da WebView2',
    },
    {
      measure: 'GIF com alvo de tamanho (Optimize / gifsicle)',
      target: '4 s',
      status: 'pendente, manual',
      how: 'gifsicle-wasm-browser exige Worker de navegador (WebView2) e não roda no Node; medir na janela com Optimize ligado',
    },
    {
      measure: 'Tamanho do GIF com qualidade visual equivalente (SSIM)',
      target: '≤90% do original no conjunto',
      status: 'pendente (reescrita em Blood)',
      how: 'comparar o GIF gerado pela reescrita contra o corpus e o original',
    },
    {
      measure: 'Executável sem auxiliares',
      target: '15 MB',
      status: 'pendente / CI da reescrita',
      how: 'medir o binário da reescrita no CI',
    },
  ];

  const resultPath = join(benchDir, 'results-original.json');
  writeFileSync(resultPath, `${JSON.stringify(results, null, 2)}\n`);
  logger(`\nwrote ${resultPath}`);
  logger(
    `RSS: initial ${initialMemory.rssMiB} MiB -> after GIF decode ${memoryAfterGifDecode.rssMiB} MiB -> after exports ${memoryAfterGifExport.rssMiB} MiB`,
  );
}

await main();
