/**
 * Generates the versioned benchmark corpus in `bench/corpus/`.
 *
 * Everything is drawn procedurally with `@napi-rs/canvas`: no character art, no
 * third-party imagery and no copyright-bearing material. Run with:
 *
 *   node bench/generate-corpus.mjs
 *
 * The frame coordinates and PRNG seeds are fixed, so the stills and the GIF are
 * reproducible byte for byte. The short video is produced by the local ffmpeg
 * when it is on PATH; otherwise the manifest records it as pending.
 */
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createCanvas, GifEncoder } from '@napi-rs/canvas';

const here = dirname(fileURLToPath(import.meta.url));
const outDir = join(here, 'corpus');
mkdirSync(outDir, { recursive: true });

function mulberry32(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function css(h, s, l, a = 1) {
  const hue = ((h % 360) + 360) % 360;
  const sat = Math.max(0, Math.min(100, s));
  const light = Math.max(0, Math.min(100, l));
  return a >= 1
    ? `hsl(${hue} ${sat}% ${light}%)`
    : `hsla(${hue} ${sat}% ${light}% / ${Math.max(0, Math.min(1, a)).toFixed(3)})`;
}

/** Paints one deterministic abstract landscape; `variant` shifts the palette. */
function paintStill(ctx, width, height, variant, options = {}) {
  const random = mulberry32(0x1000 + variant * 7919);
  const baseHue = (variant * 47 + 205) % 360;
  const { transparent = false, grain = false } = options;

  if (!transparent) {
    const sky = ctx.createLinearGradient(0, 0, width * 0.35, height);
    sky.addColorStop(0, css(baseHue, 72, 28));
    sky.addColorStop(0.45, css(baseHue + 28, 68, 48));
    sky.addColorStop(1, css(baseHue + 62, 74, 62));
    ctx.fillStyle = sky;
    ctx.fillRect(0, 0, width, height);

    const glow = ctx.createRadialGradient(
      width * (0.25 + random() * 0.5),
      height * (0.18 + random() * 0.22),
      0,
      width * 0.5,
      height * 0.35,
      Math.max(width, height) * 0.72,
    );
    glow.addColorStop(0, css(baseHue + 50, 95, 78, 0.72));
    glow.addColorStop(0.5, css(baseHue + 40, 88, 62, 0.16));
    glow.addColorStop(1, css(baseHue, 70, 35, 0));
    ctx.fillStyle = glow;
    ctx.fillRect(0, 0, width, height);

    // Layered hills or waves with deterministic sine profiles.
    const layers = 6;
    for (let layer = 0; layer < layers; layer += 1) {
      const baseline = height * (0.38 + layer * 0.1);
      const amplitude = height * (0.05 + random() * 0.06);
      const frequency = 1.5 + random() * 2.8;
      const phase = random() * Math.PI * 2;
      ctx.beginPath();
      ctx.moveTo(0, height);
      for (let step = 0; step <= 96; step += 1) {
        const x = (width * step) / 96;
        const y =
          baseline +
          Math.sin((step / 96) * Math.PI * frequency + phase) * amplitude +
          Math.sin((step / 96) * Math.PI * frequency * 2.7 + layer) * amplitude * 0.35;
        ctx.lineTo(x, y);
      }
      ctx.lineTo(width, height);
      ctx.closePath();
      const lightness = 34 - layer * 3.6 + random() * 6;
      ctx.fillStyle = css(baseHue + layer * 11, 55 + layer * 4, lightness, 0.92);
      ctx.fill();
    }
  }

  // Floating geometric shapes. With `transparent`, only these are painted and
  // the corners stay empty, so the PNG's alpha plane carries real information.
  const shapes = transparent ? 26 : 34;
  for (let index = 0; index < shapes; index += 1) {
    const x = width * random();
    const y = height * random();
    const radius = Math.max(6, Math.min(width, height) * (0.018 + random() * 0.11));
    const hue = baseHue + 20 + index * 17 + random() * 40;
    const alpha = transparent ? 0.55 + random() * 0.45 : 0.18 + random() * 0.5;
    ctx.fillStyle = css(hue, 70 + random() * 28, 48 + random() * 32, alpha);
    ctx.beginPath();
    const kind = index % 3;
    if (kind === 0) {
      ctx.arc(x, y, radius, 0, Math.PI * 2);
      ctx.fill();
    } else if (kind === 1) {
      ctx.rect(x - radius, y - radius * 0.65, radius * 2, radius * 1.3);
      ctx.fill();
    } else {
      ctx.moveTo(x, y - radius);
      ctx.lineTo(x + radius * 0.94, y + radius * 0.6);
      ctx.lineTo(x - radius * 0.94, y + radius * 0.6);
      ctx.closePath();
      ctx.fill();
    }
  }

  // Fine structural lines keep edges and texture in the test set.
  ctx.save();
  ctx.globalCompositeOperation = transparent ? 'source-over' : 'screen';
  for (let line = 0; line < 12; line += 1) {
    ctx.strokeStyle = css(baseHue + 90 + line * 13, 85, 72, transparent ? 0.4 : 0.16);
    ctx.lineWidth = Math.max(1, Math.min(width, height) * (0.0015 + random() * 0.004));
    ctx.beginPath();
    const y0 = height * random();
    const y1 = height * random();
    ctx.moveTo(0, y0);
    ctx.bezierCurveTo(width * 0.33, height * random(), width * 0.66, height * random(), width, y1);
    ctx.stroke();
  }
  ctx.restore();

  if (grain) {
    const image = ctx.getImageData(0, 0, width, height);
    const data = image.data;
    const noise = mulberry32(0x9e3779b9 + variant);
    for (let offset = 0; offset < data.length; offset += 4) {
      const n = (noise() - 0.5) * 16;
      data[offset] = Math.max(0, Math.min(255, data[offset] + n));
      data[offset + 1] = Math.max(0, Math.min(255, data[offset + 1] + n));
      data[offset + 2] = Math.max(0, Math.min(255, data[offset + 2] + n));
    }
    ctx.putImageData(image, 0, 0);
  }
}

function paintCardFrame(ctx, width, height, phase) {
  const angle = phase * Math.PI * 2;
  const sky = ctx.createLinearGradient(0, 0, width * 0.25, height);
  sky.addColorStop(0, css(232, 68, 22));
  sky.addColorStop(0.5, css(292, 62, 42));
  sky.addColorStop(1, css(18, 78, 62));
  ctx.fillStyle = sky;
  ctx.fillRect(0, 0, width, height);

  // A warm sun whose reflection drives a slow colour pulse.
  const sunX = width * (0.5 + Math.sin(angle) * 0.22);
  const sunY = height * (0.3 + Math.cos(angle * 2) * 0.045);
  const sunRadius = width * 0.19;
  const glow = ctx.createRadialGradient(sunX, sunY, 0, sunX, sunY, sunRadius * 3.2);
  glow.addColorStop(0, css(44, 100, 84, 0.95));
  glow.addColorStop(0.35, css(24, 94, 62, 0.52));
  glow.addColorStop(1, css(18, 80, 48, 0));
  ctx.fillStyle = glow;
  ctx.fillRect(0, 0, width, height);
  ctx.fillStyle = css(48, 100, 82, 0.96);
  ctx.beginPath();
  ctx.arc(sunX, sunY, sunRadius, 0, Math.PI * 2);
  ctx.fill();

  // Moving hills: smooth bands so adjacent frames share most of their detail.
  for (let layer = 0; layer < 5; layer += 1) {
    const baseline = height * (0.5 + layer * 0.095);
    const amplitude = height * (0.035 + layer * 0.01);
    const speed = layer % 2 === 0 ? 1 : -1;
    ctx.beginPath();
    ctx.moveTo(0, height);
    for (let step = 0; step <= 90; step += 1) {
      const x = (width * step) / 90;
      const y =
        baseline +
        Math.sin((step / 90) * Math.PI * (2.2 + layer * 0.7) + angle * speed + layer) * amplitude;
      ctx.lineTo(x, y);
    }
    ctx.lineTo(width, height);
    ctx.closePath();
    ctx.fillStyle = css(252 - layer * 14, 58 + layer * 3, 24 + layer * 5, 0.96);
    ctx.fill();
  }

  // Orbiting markers: crisp circles and triangles that keep each frame unique.
  for (let orb = 0; orb < 9; orb += 1) {
    const orbit = angle * (orb % 2 === 0 ? 1 : -1) + orb * 0.73;
    const cx = width * (0.5 + Math.cos(orbit) * (0.2 + (orb % 3) * 0.1));
    const cy = height * (0.38 + Math.sin(orbit * 1.15) * (0.14 + (orb % 4) * 0.035));
    const radius = width * (0.022 + (orb % 4) * 0.012);
    ctx.fillStyle = css(175 + orb * 26, 82, 62 + (orb % 3) * 9, 0.86);
    ctx.beginPath();
    if (orb % 3 === 0) {
      ctx.arc(cx, cy, radius, 0, Math.PI * 2);
    } else if (orb % 3 === 1) {
      ctx.moveTo(cx, cy - radius * 1.3);
      ctx.lineTo(cx + radius * 1.15, cy + radius);
      ctx.lineTo(cx - radius * 1.15, cy + radius);
      ctx.closePath();
    } else {
      ctx.rect(cx - radius, cy - radius, radius * 2, radius * 2);
    }
    ctx.fill();
  }

  // Diagonal light streaks give the GIF fine anti-aliased edges to compress.
  ctx.save();
  ctx.globalCompositeOperation = 'screen';
  for (let streak = 0; streak < 7; streak += 1) {
    ctx.strokeStyle = css(200 + streak * 19, 90, 80, 0.22);
    ctx.lineWidth = Math.max(1.5, width * 0.008);
    ctx.beginPath();
    const offset = ((phase * 0.6 + streak / 7) % 1) * width * 1.4 - width * 0.2;
    ctx.moveTo(offset, 0);
    ctx.lineTo(offset + width * 0.35, height);
    ctx.stroke();
  }
  ctx.restore();
}

function encodeGifFrames(path, width, height, frameCount, paint) {
  const canvas = createCanvas(width, height);
  const ctx = canvas.getContext('2d');
  const encoder = new GifEncoder(width, height, { repeat: 0, quality: 10 });
  for (let index = 0; index < frameCount; index += 1) {
    paint(ctx, width, height, index / frameCount, index);
    const { data } = ctx.getImageData(0, 0, width, height);
    encoder.addFrame(new Uint8Array(data.buffer, data.byteOffset, data.byteLength), width, height, {
      delay: 40,
    });
  }
  const bytes = encoder.finish();
  writeFileSync(path, bytes);
  return bytes;
}

const manifest = {
  description: 'Synthetic benchmark corpus for mudae-crop; generated, no third-party imagery.',
  generator: 'bench/generate-corpus.mjs',
  license: 'Generated by this repository (no copyright-bearing input).',
  files: [],
};

function record(name, bytes, details = {}) {
  manifest.files.push({
    name,
    bytes: bytes.length,
    sha256: createHash('sha256').update(bytes).digest('hex'),
    ...details,
  });
  console.log(`${name}: ${bytes.length} bytes`);
}

// --- PNG stills across the Mudae proportions -------------------------------
const stills = [
  { name: 'png-9x14-portrait-450x700.png', width: 450, height: 700, variant: 1 },
  { name: 'png-14x9-landscape-700x450.png', width: 700, height: 450, variant: 2 },
  { name: 'png-4x5-portrait-800x1000.png', width: 800, height: 1000, variant: 3 },
  { name: 'png-3x4-portrait-900x1200.png', width: 900, height: 1200, variant: 4 },
  { name: 'png-2x3-portrait-1000x1500.png', width: 1000, height: 1500, variant: 5 },
  { name: 'png-1x1-square-800x800.png', width: 800, height: 800, variant: 6 },
  { name: 'png-16x9-landscape-1920x1080.png', width: 1920, height: 1080, variant: 7 },
  { name: 'png-21x9-wide-1680x720.png', width: 1680, height: 720, variant: 8 },
  { name: 'png-alpha-square-512x512.png', width: 512, height: 512, variant: 9, transparent: true },
];
for (const still of stills) {
  const canvas = createCanvas(still.width, still.height);
  const ctx = canvas.getContext('2d');
  if (!still.transparent) {
    ctx.fillStyle = '#000000';
    ctx.fillRect(0, 0, still.width, still.height);
  }
  paintStill(ctx, still.width, still.height, still.variant, {
    transparent: still.transparent,
  });
  const bytes = canvas.toBuffer('image/png');
  writeFileSync(join(outDir, still.name), bytes);
  record(still.name, bytes, {
    kind: 'png',
    width: still.width,
    height: still.height,
    transparent: Boolean(still.transparent),
  });
}

// --- 12 MP JPEG -------------------------------------------------------------
{
  const width = 4000;
  const height = 3000;
  const canvas = createCanvas(width, height);
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = '#000000';
  ctx.fillRect(0, 0, width, height);
  paintStill(ctx, width, height, 12, { grain: true });
  const bytes = canvas.toBuffer('image/jpeg', 85);
  const name = 'jpeg-12mp-4000x3000.jpg';
  writeFileSync(join(outDir, name), bytes);
  record(name, bytes, { kind: 'jpeg', width, height, quality: 85 });
}

// --- 150-frame animated GIF at Carta 2x (450x700) --------------------------
{
  const width = 450;
  const height = 700;
  const frames = 150;
  const name = 'gif-card-450x700-150f.gif';
  const bytes = encodeGifFrames(join(outDir, name), width, height, frames, (ctx, w, h, phase) =>
    paintCardFrame(ctx, w, h, phase),
  );
  record(name, bytes, { kind: 'gif', width, height, frames, delayMs: 40, loopCount: 0 });
}

// --- Short video when ffmpeg is available ----------------------------------
{
  const width = 450;
  const height = 700;
  const frames = 60;
  const fps = 30;
  const name = 'video-450x700-30fps-2s.mp4';
  const probe = spawnSync('ffmpeg', ['-version'], { encoding: 'utf8' });
  if (probe.error || probe.status !== 0) {
    manifest.files.push({
      name,
      kind: 'video',
      status: 'pending',
      reason: 'ffmpeg is not available on PATH',
    });
    console.log(`${name}: pending (ffmpeg not found)`);
  } else {
    const canvas = createCanvas(width, height);
    const ctx = canvas.getContext('2d');
    const frameBytes = width * height * 4;
    const raw = Buffer.allocUnsafe(frameBytes * frames);
    for (let index = 0; index < frames; index += 1) {
      paintCardFrame(ctx, width, height, index / frames + 0.25);
      const { data } = ctx.getImageData(0, 0, width, height);
      Buffer.from(data.buffer, data.byteOffset, data.byteLength).copy(raw, index * frameBytes);
    }
    const result = spawnSync(
      'ffmpeg',
      [
        '-y',
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgba',
        '-s',
        `${width}x${height}`,
        '-r',
        String(fps),
        '-i',
        '-',
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        '-preset',
        'medium',
        '-crf',
        '23',
        '-movflags',
        '+faststart',
        '-an',
        join(outDir, name),
      ],
      { input: raw, maxBuffer: 16 * 1024 * 1024 },
    );
    if (result.status !== 0) {
      manifest.files.push({
        name,
        kind: 'video',
        status: 'pending',
        reason: `ffmpeg failed: ${String(result.stderr ?? '').trim()}`,
      });
      console.log(`${name}: pending (ffmpeg failed)`);
    } else {
      const bytes = readFileSync(join(outDir, name));
      record(name, bytes, { kind: 'video', width, height, frames, fps });
    }
  }
}

writeFileSync(join(outDir, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);
console.log('wrote bench/corpus/manifest.json');
