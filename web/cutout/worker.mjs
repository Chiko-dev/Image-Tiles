// Finds the subject of a picture, on this device. The picture goes no further
// than this file. Everything it needs is downloaded once, from this site.
import * as ort from './ort.wasm.bundle.min.mjs';

const MODEL = 'isnet-896.onnx';
const SIDE = 896;
const STORE = 'cutout-1';

ort.env.wasm.numThreads = 1;
ort.env.wasm.wasmPaths = { wasm: new URL('./ort-wasm-simd-threaded.wasm', import.meta.url).href };

async function readModel() {
  const url = new URL(MODEL, import.meta.url).href;
  // Private windows may refuse storage. Then it is downloaded each time.
  const store = await caches.open(STORE).catch(() => null);
  const stored = await store?.match(url).catch(() => null);
  if (stored) return new Uint8Array(await stored.arrayBuffer());

  const reply = await fetch(url);
  if (!reply.ok) throw new Error(`Download failed: ${reply.status}`);
  const total = Number(reply.headers.get('content-length')) || 47e6;
  const parts = [];
  let size = 0;
  const reader = reply.body.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    parts.push(value);
    size += value.length;
    postMessage({ progress: Math.min(1, size / total) });
  }
  const model = new Uint8Array(size);
  let at = 0;
  for (const part of parts) {
    model.set(part, at);
    at += part.length;
  }
  await store?.put(url, new Response(model)).catch(() => {});
  return model;
}

onmessage = async ({ data }) => {
  try {
    const model = await readModel();
    postMessage({ progress: 1 });
    const session = await ort.InferenceSession.create(model, { executionProviders: ['wasm'] });
    const input = new ort.Tensor('float32', data, [1, 3, SIDE, SIDE]);
    const result = await session.run({ [session.inputNames[0]]: input });
    const mask = new Float32Array(result[session.outputNames[0]].data);
    postMessage({ mask }, [mask.buffer]);
  } catch (e) {
    postMessage({ error: String(e) });
  }
};
