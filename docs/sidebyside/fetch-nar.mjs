// NAR download, Cache Storage sharing, pure-JS zstd decompression, and SHA-256 verification.
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).
import { checkHash } from "./nar.mjs";

const CACHE = "nars-v1";
const DOWNLOAD_MAX_ATTEMPTS = 4;
const RETRY_BASE_MS = 400;
const isMobileDevice =
  typeof navigator !== "undefined" &&
  (/iPhone|iPad|iPod|Android|Mobi/i.test(navigator.userAgent || "") ||
    (navigator.platform === "MacIntel" && (navigator.maxTouchPoints || 0) > 1));

function isRetryableError(err) {
  if (typeof err?.status === "number") {
    return err.status === 408 || err.status === 429 || err.status >= 500;
  }
  return true;
}

async function fetchWithRetry(info, { maxAttempts = DOWNLOAD_MAX_ATTEMPTS, baseDelayMs = RETRY_BASE_MS } = {}) {
  let lastErr;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      const res = await fetch(info.url);
      if (!res.ok) {
        const err = Object.assign(new Error(`HTTP ${res.status}`), { status: res.status });
        throw err;
      }
      const bytes = new Uint8Array(await res.arrayBuffer());
      if (bytes.length !== info.fileSize) {
        throw new Error(`download is ${bytes.length} bytes, expected ${info.fileSize}`);
      }
      return bytes;
    } catch (err) {
      lastErr = err;
      if (attempt >= maxAttempts || !isRetryableError(err)) throw err;
      const delay = baseDelayMs * 2 ** (attempt - 1) + Math.floor(Math.random() * 150);
      await new Promise((r) => setTimeout(r, delay));
    }
  }
  throw lastErr;
}

async function download(info, opts) {
  const get = () => fetchWithRetry(info, opts);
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

const DECODERS = isMobileDevice
  ? 2
  : Math.min(4, Math.max(2, Math.floor((globalThis.navigator?.hardwareConcurrency || 4) / 2)));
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
    const d = { worker, jobs, queuedBytes: 0 };
    worker.onmessage = ({ data }) => {
      const job = jobs.get(data.id);
      jobs.delete(data.id);
      if (job) d.queuedBytes = Math.max(0, d.queuedBytes - job.size);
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
      d.queuedBytes = 0;
      worker.terminate();
      const idx = decoders.indexOf(d);
      if (idx >= 0) decoders.splice(idx, 1);
    };
    decoders.push(d);
    return d;
  }
  return decoders.reduce((a, b) =>
    b.queuedBytes < a.queuedBytes || (b.queuedBytes === a.queuedBytes && b.jobs.size < a.jobs.size) ? b : a,
  );
}

function unpackWithWorker(info, compressed) {
  const d = decoder();
  const { worker, jobs } = d;
  const id = nextId++;
  const size = info.narSize || compressed.byteLength;
  d.queuedBytes += size;
  return new Promise((resolve, reject) => {
    jobs.set(id, { resolve, reject, size });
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

export async function fetchNar(info, what, opts) {
  const compressed = await download(info, opts).catch((err) => {
    throw new Error(`${what}: ${err.message ?? err}`);
  });
  const nar = await unpack(info, compressed);
  await checkHash(nar, info.narHash, what);
  return nar;
}
