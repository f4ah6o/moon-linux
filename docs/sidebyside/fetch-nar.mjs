// NAR download, Cache Storage sharing, pure-JS zstd decompression, and SHA-256 verification.
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).
import { checkHash } from "./nar.mjs";

const CACHE = "nars-v1";
const isMobileDevice =
  typeof navigator !== "undefined" &&
  (/iPhone|iPad|iPod|Android|Mobi/i.test(navigator.userAgent || "") ||
    (navigator.platform === "MacIntel" && (navigator.maxTouchPoints || 0) > 1));

async function download(info) {
  const get = async () => {
    const res = await fetch(info.url);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const bytes = new Uint8Array(await res.arrayBuffer());
    if (bytes.length !== info.fileSize) {
      throw new Error(`download is ${bytes.length} bytes, expected ${info.fileSize}`);
    }
    return bytes;
  };
  if (!globalThis.caches || !globalThis.navigator?.locks) return get();
  return new Promise((resolve, reject) => {
    void navigator.locks.request(`nar ${info.url}`, async () => {
      const cache = await caches.open(CACHE).catch(() => undefined);
      const hit = await cache?.match(info.url).catch(() => undefined);
      const cached = await hit?.arrayBuffer().catch(() => undefined);
      if (cached?.byteLength === info.fileSize) return new Uint8Array(cached);

      const bytes = await get();
      const response = cache ? new Response(bytes.slice()) : undefined;
      resolve(bytes);
      if (cache && response) await cache.put(info.url, response).catch(() => {});
      return bytes;
    }).then(resolve, reject);
  });
}

const DECODERS = 2;
const decoders = [];
let nextId = 0;
let workerDisabled = isMobileDevice || typeof Worker === "undefined";
let fzstdPromise;

async function decodeZstdInThread(compressed, size) {
  await new Promise((r) => setTimeout(r, 0));
  fzstdPromise ??= import("../vendor/fzstd/index.mjs");
  const { Decompress } = await fzstdPromise;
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

function decoder() {
  if (decoders.length < DECODERS) {
    const jobs = new Map();
    const worker = new Worker(new URL("./unzstd.worker.mjs", import.meta.url), { type: "module" });
    const d = { worker, jobs };
    worker.onmessage = ({ data }) => {
      const job = jobs.get(data.id);
      jobs.delete(data.id);
      if (data.error) job?.reject(new Error(data.error));
      else job?.resolve(data.out);
    };
    worker.onerror = (e) => {
      const detail = e?.message || e?.type || "worker error";
      const crashErr = Object.assign(new Error(`the NAR decoder crashed: ${detail}`), {
        workerCrashed: true,
      });
      for (const job of jobs.values()) job.reject(crashErr);
      jobs.clear();
      worker.terminate();
      const idx = decoders.indexOf(d);
      if (idx >= 0) decoders.splice(idx, 1);
    };
    decoders.push(d);
    return d;
  }
  return decoders.reduce((a, b) => (b.jobs.size < a.jobs.size ? b : a));
}

function unpackWithWorker(info, compressed) {
  const { worker, jobs } = decoder();
  const id = nextId++;
  return new Promise((resolve, reject) => {
    jobs.set(id, { resolve, reject });
    worker.postMessage({ id, compressed, size: info.narSize }, [compressed.buffer]);
  });
}

async function unpack(info, compressed) {
  if (info.compression === "none") return compressed;
  if (workerDisabled) return decodeZstdInThread(compressed, info.narSize);
  try {
    return await unpackWithWorker(info, compressed);
  } catch (err) {
    if (!err?.workerCrashed && err?.name !== "SecurityError") throw err;
    workerDisabled = true;
    const retryBytes = compressed.byteLength === info.fileSize ? compressed : await download(info);
    return decodeZstdInThread(retryBytes, info.narSize);
  }
}

export async function fetchNar(info, what) {
  const compressed = await download(info).catch((err) => {
    throw new Error(`${what}: ${err.message ?? err}`);
  });
  const nar = await unpack(info, compressed);
  await checkHash(nar, info.narHash, what);
  return nar;
}
