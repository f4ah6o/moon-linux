// Pure JavaScript Zstandard NAR decompressor worker using fzstd (MIT, zero WebAssembly).
// Replaces the zstddec WebAssembly worker for Wasm-less operation.
import { Decompress } from "../vendor/fzstd/index.mjs";

function decodeZstdJs(compressed, size) {
  const out = new Uint8Array(size);
  let at = 0;
  new Decompress((chunk) => {
    if (at + chunk.length > size) throw new Error("NAR longer than the narinfo says");
    out.set(chunk, at);
    at += chunk.length;
  }).push(compressed, true);
  if (at !== size) throw new Error(`NAR is ${at} bytes, the narinfo says ${size}`);
  return out;
}

self.onmessage = ({ data: { id, compressed, size } }) => {
  try {
    const out = decodeZstdJs(compressed, size);
    self.postMessage({ id, out }, [out.buffer]);
  } catch (err) {
    self.postMessage({ id, error: err instanceof Error ? err.message : String(err) });
  }
};
