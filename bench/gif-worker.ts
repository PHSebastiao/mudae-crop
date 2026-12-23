import { parentPort } from 'node:worker_threads';
import { encodeGifFrame } from '../src/core/gif';

interface EncodeRequest {
  readonly id: number;
  readonly pixels: Uint8ClampedArray;
}

parentPort?.on('message', (request: EncodeRequest) => {
  try {
    const encoded = encodeGifFrame(request.pixels);
    parentPort?.postMessage(
      {
        id: request.id,
        ok: true,
        palette: encoded.palette,
        transparentIndex: encoded.transparentIndex,
        minCodeSize: encoded.minCodeSize,
        data: encoded.data,
        pixels: encoded.pixels,
      },
      [encoded.data.buffer],
    );
  } catch (error) {
    parentPort?.postMessage({ id: request.id, ok: false, error: String(error) });
  }
});
