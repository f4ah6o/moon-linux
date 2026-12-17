/**
 * Minimal zero-dependency POSIX ustar tar + gzip + resilient fetch utilities
 * for browser and Node.js. Pure JS — zero WebAssembly API usage.
 */

const textDecoder = new TextDecoder("utf-8");
const textEncoder = new TextEncoder();

/**
 * Fetch a binary asset with CORS, no credentials, streaming progress, and
 * automatic retry with exponential backoff on transient network errors
 * (e.g., stale HTTP/2 connections -> TypeError: Failed to fetch) or 5xx.
 */
export async function fetchBytesWithRetry(
  url,
  { onProgress, maxAttempts = 4, baseDelayMs = 400, fetchImpl = globalThis.fetch } = {},
) {
  let lastErr = null;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      const init = {
        mode: "cors",
        credentials: "omit",
        ...(attempt > 1 ? { cache: "no-store" } : {}),
      };
      const res = await fetchImpl(url, init);
      if (!res.ok) {
        const err = new Error(`HTTP ${res.status} fetching ${url}`);
        // Retry on 5xx / 429; fail fast on 4xx client errors
        if (res.status >= 500 || res.status === 429) {
          throw err;
        }
        throw Object.assign(err, { noRetry: true });
      }
      const total = Number(res.headers?.get?.("content-length") || 0);
      if (!res.body || typeof res.body.getReader !== "function") {
        const bytes = new Uint8Array(await res.arrayBuffer());
        if (onProgress) onProgress(bytes.length, total || bytes.length);
        return bytes;
      }
      const reader = res.body.getReader();
      const chunks = [];
      let received = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        chunks.push(value);
        received += value.length;
        if (onProgress) onProgress(received, total);
      }
      const out = new Uint8Array(received);
      let off = 0;
      for (const c of chunks) {
        out.set(c, off);
        off += c.length;
      }
      return out;
    } catch (err) {
      lastErr = err;
      if (err?.noRetry || attempt >= maxAttempts) throw err;
      const delay = baseDelayMs * Math.pow(2, attempt - 1);
      await new Promise((r) => setTimeout(r, delay));
    }
  }
  throw lastErr;
}

export async function gunzip(bytes) {
  const ds = new DecompressionStream("gzip");
  const stream = new Blob([bytes]).stream().pipeThrough(ds);
  const buf = await new Response(stream).arrayBuffer();
  return new Uint8Array(buf);
}

/**
 * Build an uncompressed POSIX ustar tar archive from [{ path, data, mode? }].
 * Paths should be relative (no leading '/'). Supports paths up to 255 chars via ustar prefix.
 */
export function buildTar(entries) {
  const blocks = [];
  for (const entry of entries) {
    const cleanPath = entry.path.replace(/^\/+/, "");
    const data = typeof entry.data === "string" ? textEncoder.encode(entry.data) : entry.data;
    const mode = entry.mode ?? 0o644;

    let name = cleanPath;
    let prefix = "";
    if (name.length > 100) {
      const splitIdx = name.lastIndexOf("/", 154);
      if (splitIdx > 0 && name.length - splitIdx - 1 <= 100) {
        prefix = name.slice(0, splitIdx);
        name = name.slice(splitIdx + 1);
      }
    }

    const header = new Uint8Array(512);
    const writeStr = (off, str, max) => {
      const bytes = textEncoder.encode(str);
      header.set(bytes.subarray(0, max), off);
    };
    const writeOctal = (off, val, width) => {
      const s = val.toString(8).padStart(width - 1, "0") + "\0";
      writeStr(off, s, width);
    };

    writeStr(0, name, 100);
    writeOctal(100, mode, 8);
    writeOctal(108, 0, 8);
    writeOctal(116, 0, 8);
    writeOctal(124, data.length, 12);
    writeOctal(136, Math.floor(Date.now() / 1000), 12);
    header.fill(0x20, 148, 156);
    header[156] = 0x30; // '0' regular file
    writeStr(257, "ustar\0", 6);
    writeStr(263, "00", 2);
    if (prefix) writeStr(345, prefix, 155);

    let sum = 0;
    for (let i = 0; i < 512; i++) sum += header[i];
    const chk = sum.toString(8).padStart(6, "0") + "\0 ";
    writeStr(148, chk, 8);

    blocks.push(header);
    if (data.length > 0) {
      blocks.push(data);
      const pad = (512 - (data.length % 512)) % 512;
      if (pad > 0) blocks.push(new Uint8Array(pad));
    }
  }
  blocks.push(new Uint8Array(1024));
  const total = blocks.reduce((s, b) => s + b.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const b of blocks) {
    out.set(b, off);
    off += b.length;
  }
  return out;
}

/**
 * Parse an uncompressed ustar tar archive into [{ path, data, mode, type }].
 */
export function parseTar(buf) {
  const entries = [];
  let off = 0;
  const len = buf.length;

  const readStr = (start, maxLen) => {
    let end = start;
    const limit = Math.min(start + maxLen, len);
    while (end < limit && buf[end] !== 0) end++;
    return textDecoder.decode(buf.subarray(start, end));
  };

  while (off + 512 <= len) {
    let allZero = true;
    for (let i = 0; i < 512; i++) {
      if (buf[off + i] !== 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) break;

    const name = readStr(off, 100);
    const modeStr = readStr(off + 100, 8).trim();
    const sizeStr = readStr(off + 124, 12).trim();
    const typeFlag = buf[off + 156];
    const prefix = readStr(off + 345, 155);

    const mode = parseInt(modeStr, 8) || 0o644;
    const size = parseInt(sizeStr, 8) || 0;
    const fullPath = prefix ? `${prefix}/${name}` : name;

    off += 512;
    const data = buf.subarray(off, off + size);
    const padded = Math.ceil(size / 512) * 512;
    off += padded;

    if (typeFlag === 0x35) {
      entries.push({ path: fullPath, type: "dir", mode, data: new Uint8Array(0) });
    } else if (typeFlag === 0 || typeFlag === 0x30) {
      entries.push({ path: fullPath, type: "file", mode, data: new Uint8Array(data) });
    }
  }
  return entries;
}

export async function extractTarGzToMemoryFs(gzBytes, memFs, { onProgress } = {}) {
  const raw = await gunzip(gzBytes);
  const entries = parseTar(raw);
  let count = 0;
  for (const e of entries) {
    const p = "/" + e.path.replace(/^\/+/, "");
    if (e.type === "dir") {
      memFs.mkdirp(p, { mode: e.mode });
    } else {
      memFs.writeFile(p, e.data, { mode: e.mode });
    }
    count++;
    if (onProgress && count % 100 === 0) onProgress(count, entries.length);
  }
  if (onProgress) onProgress(entries.length, entries.length);
  return entries.length;
}
