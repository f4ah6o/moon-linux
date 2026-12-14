// Lazy /nix/store 9P filesystem backed by cache.nixos.org.
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).
import { fetchNar } from "./fetch-nar.mjs";
import { parseListing, parseNar } from "./nar.mjs";

const PARALLEL = 8;
const PREFETCH_MAX_BYTES = 16 * 2 ** 20;
const LISTING_TIMEOUT_MS = 15_000;

const fsError = (code, message) => Object.assign(new Error(message), { code });

export class Store {
  constructor(manifest, onEvent = () => {}) {
    this.manifest = manifest;
    this.onEvent = onEvent;
    this.trees = new Map();
    this.nars = new Map();
    this.listings = new Map();
    this.queue = [];
    this.running = 0;
    this.touched = new Set();
    this.stats = { fetched: 0, bytes: 0 };
  }

  prefetch(basename, urgent = false) {
    this.nar(basename, urgent).catch(() => {});
  }

  info(basename) {
    const info = this.manifest.paths[basename];
    if (!info) throw fsError("ENOENT", `${basename} is not in the closure`);
    return info;
  }

  nar(basename, urgent) {
    let job = this.nars.get(basename);
    if (job) {
      const queued = urgent && this.queue.find((q) => q.basename === basename);
      if (queued) queued.urgent = true;
    } else {
      job = this.load(basename, this.info(basename), urgent);
      this.nars.set(basename, job);
    }
    return job;
  }

  async load(basename, info, urgent) {
    if (this.running < PARALLEL) this.running++;
    else await new Promise((start) => this.queue.push({ basename, urgent, start }));
    try {
      const tree = parseNar(await fetchNar(info, basename));
      this.trees.set(basename, tree);
      this.stats.fetched++;
      this.stats.bytes += info.fileSize;
      this.onEvent({ type: "fetched", basename, bytes: info.fileSize }, this.stats);
      return tree;
    } catch (err) {
      this.nars.delete(basename);
      this.onEvent({ type: "failed", basename, error: String(err?.message ?? err) }, this.stats);
      throw err;
    } finally {
      const idx = this.queue.findIndex((q) => q.urgent);
      const [next] = this.queue.splice(Math.max(0, idx), 1);
      if (next) next.start();
      else this.running--;
    }
  }

  listing(basename) {
    let listing = this.listings.get(basename);
    if (!listing) {
      const url = new URL(`/${basename.slice(0, 32)}.ls`, this.info(basename).url);
      listing = fetch(url, { signal: AbortSignal.timeout(LISTING_TIMEOUT_MS) })
        .then((res) => (res.ok ? res.json() : null))
        .then((json) => (json ? parseListing(json) : null))
        .catch(() => null);
      this.listings.set(basename, listing);
    }
    return listing;
  }

  async node(path, needData) {
    const [basename = "", ...rest] = path.split("/").filter(Boolean);
    const rel = rest.join("/");
    if (!this.touched.has(basename)) {
      this.touched.add(basename);
      for (const ref of this.info(basename).references) {
        if ((this.manifest.paths[ref]?.fileSize ?? Infinity) <= PREFETCH_MAX_BYTES) this.prefetch(ref);
      }
    }
    let tree = this.trees.get(basename);
    if (!tree && !needData) {
      const listing = this.listing(basename);
      const pending = this.nars.get(basename);
      tree = (await (pending ? Promise.race([listing, pending.catch(() => listing)]) : listing)) ?? undefined;
      tree ??= this.trees.get(basename);
    }
    tree ??= await this.nar(basename, true);
    const node = tree.get(rel);
    if (!node) throw fsError("ENOENT", `${path}: no such file`);
    if (needData && node.type === "file" && !node.data) return (await this.nar(basename, true)).get(rel);
    return node;
  }

  async getattr(path) {
    if (path === "/") return { type: "dir", mode: 0o555 };
    const n = await this.node(path, false);
    if (n.type === "file") return { type: "file", mode: n.executable ? 0o555 : 0o444, size: n.size, mtimeMs: 1000 };
    if (n.type === "dir") return { type: "dir", mode: 0o555, mtimeMs: 1000 };
    return { type: "symlink", mode: 0o777, size: n.target.length, mtimeMs: 1000 };
  }

  async readdir(path) {
    if (path === "/") return Object.keys(this.manifest.paths).map((name) => ({ name, type: "dir" }));
    const n = await this.node(path, false);
    if (n.type !== "dir") throw fsError("ENOTDIR", `${path}: not a directory`);
    return Promise.all(n.entries.map(async (name) => ({ name, type: (await this.node(`${path}/${name}`, false)).type })));
  }

  async readlink(path) {
    const n = await this.node(path, false);
    if (n.type !== "symlink") throw fsError("EINVAL", `${path}: not a symlink`);
    return n.target;
  }

  async open(path) {
    const n = await this.node(path, true);
    if (n.type !== "file") throw fsError(n.type === "dir" ? "EISDIR" : "ELOOP", `${path}: not a regular file`);
    const data = n.data;
    return { read: (offset, length) => data.subarray(offset, offset + length) };
  }
}
