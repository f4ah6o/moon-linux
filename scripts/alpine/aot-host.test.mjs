import assert from "node:assert/strict";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import {
  KWBLK_ERR_EIO,
  KWBLK_ERR_ENODEV,
  KWBLK_ERR_EOPNOTSUPP,
  KWBLK_OP_FLUSH,
  KWBLK_OP_READ,
  KWBLK_OP_WRITE,
  KWBLK_OP_WRITE_ZEROES,
  copyFromGuestMemory,
  createIdbDiskBackend,
  createJspiSwitchHost,
  createMemoryDiskBackend,
  createOpfsDiskBackend,
  createPersistentKwBlk,
  createVsockHost,
  createWasm2MoonKernelDescriptor,
  instantiateWasm2MoonKernel,
  VSOCK_IRQ_BIT,
  VSOCK_OP_REQUEST,
  VSOCK_OP_RESPONSE,
  VSOCK_OP_RW,
  VSOCK_OP_SHUTDOWN,
  VSOCK_SHUTDOWN_SEND,
  loadSplitAotModule,
  runAotHostDiagnostics,
  selectBestDiskBackend,
  installWasm2MoonRuntime,
  createWasm2MoonModule,
  getWasm2MoonHostApi,
  instantiateWasm2MoonModule,
  Wasm2MoonMemory,
  Wasm2MoonGlobal,
  Wasm2MoonModule,
  Wasm2MoonSuspending,
  wasm2MoonPromising,
} from "../../docs/aot-host.mjs";

function writeReq(mem, reqPtr, { devIdx, op, sector, nbytes, segments = [] }) {
  const dv = new DataView(mem.buffer, mem.byteOffset, mem.byteLength);
  dv.setInt32(reqPtr, devIdx, true);
  dv.setInt32(reqPtr + 4, op, true);
  dv.setBigInt64(reqPtr + 8, BigInt(sector), true);
  dv.setBigInt64(reqPtr + 16, BigInt(nbytes), true);
  dv.setInt32(reqPtr + 24, segments.length, true);
  for (let i = 0; i < segments.length; i++) {
    const sp = reqPtr + 32 + i * 16;
    dv.setBigInt64(sp, BigInt(segments[i].addr), true);
    dv.setBigInt64(sp + 8, BigInt(segments[i].len), true);
  }
}

test("createPersistentKwBlk handles multi-disk wda/wdb scatter-gather write-through persistence", async () => {
  const persistStore = {};
  const kwroot = createMemoryDiskBackend(new Uint8Array(1024).fill(0x55));
  const kwdata = createMemoryDiskBackend(new Uint8Array(2048), { persistStore });

  const kwblk = createPersistentKwBlk();
  const wda = kwblk.attach("kwroot", kwroot, { readOnly: true });
  const wdb = kwblk.attach("kwdata", kwdata);
  assert.equal(wda, 0);
  assert.equal(wdb, 1);

  const mem = new Uint8Array(4096);
  const dv = new DataView(mem.buffer);
  assert.equal(kwblk.info(mem, wda, 0), 0);
  assert.equal(dv.getBigInt64(0, true), 1024n);
  assert.equal(dv.getInt32(8, true), 1); // read-only
  assert.equal(dv.getInt32(12, true), 512);

  assert.equal(kwblk.info(mem, wdb, 0), 0);
  assert.equal(dv.getBigInt64(0, true), 2048n);
  assert.equal(dv.getInt32(8, true), 0); // read-write

  // Write "MOON!" across two scatter-gather segments to /dev/wdb sector 1 (offset 512)
  mem.set(new TextEncoder().encode("MOON"), 256);
  mem[300] = 0x21; // '!'
  writeReq(mem, 0, {
    devIdx: wdb,
    op: KWBLK_OP_WRITE,
    sector: 1,
    nbytes: 5,
    segments: [
      { addr: 256, len: 4 },
      { addr: 300, len: 1 },
    ],
  });
  assert.equal(kwblk.submit(mem, 0), 0);

  writeReq(mem, 0, { devIdx: wdb, op: KWBLK_OP_FLUSH, sector: 0, nbytes: 0 });
  assert.equal(kwblk.submit(mem, 0), 0);
  assert.equal(persistStore.flushes, 1);
  assert.equal(
    new TextDecoder().decode(persistStore.bytes.subarray(512, 517)),
    "MOON!",
  );

  // Read-only wda rejects writes
  writeReq(mem, 0, {
    devIdx: wda,
    op: KWBLK_OP_WRITE,
    sector: 0,
    nbytes: 4,
    segments: [{ addr: 256, len: 4 }],
  });
  assert.equal(kwblk.submit(mem, 0), KWBLK_ERR_EIO);

  // Re-attach from persisted store (reboot simulation) and read back
  const kwblk2 = createPersistentKwBlk();
  const wdb2 = kwblk2.attach("kwdata", createMemoryDiskBackend(persistStore.bytes));
  const mem2 = new Uint8Array(1024);
  writeReq(mem2, 0, {
    devIdx: wdb2,
    op: KWBLK_OP_READ,
    sector: 1,
    nbytes: 5,
    segments: [{ addr: 512, len: 5 }],
  });
  assert.equal(kwblk2.submit(mem2, 0), 0);
  assert.equal(new TextDecoder().decode(mem2.subarray(512, 517)), "MOON!");

  // WRITE_ZEROES + error codes
  writeReq(mem, 0, { devIdx: wdb, op: KWBLK_OP_WRITE_ZEROES, sector: 1, nbytes: 5 });
  assert.equal(kwblk.submit(mem, 0), 0);
  assert.deepEqual(persistStore.bytes.subarray(512, 517), new Uint8Array(5));

  writeReq(mem, 0, { devIdx: 9, op: KWBLK_OP_READ, sector: 0, nbytes: 0 });
  assert.equal(kwblk.submit(mem, 0), KWBLK_ERR_ENODEV);

  writeReq(mem, 0, { devIdx: wdb, op: 99, sector: 0, nbytes: 0 });
  assert.equal(kwblk.submit(mem, 0), KWBLK_ERR_EOPNOTSUPP);
});

test("createOpfsDiskBackend persists via SyncAccessHandle (Web Worker mode)", async () => {
  let backing = new Uint8Array(0);
  let flushed = 0;
  const mockDirHandle = {
    async getFileHandle() {
      return {
        async createSyncAccessHandle() {
          return {
            getSize: () => backing.byteLength,
            truncate: (n) => {
              const next = new Uint8Array(n);
              next.set(backing.subarray(0, Math.min(n, backing.byteLength)));
              backing = next;
            },
            read: (dst, { at = 0 } = {}) => {
              dst.set(backing.subarray(at, at + dst.byteLength));
              return dst.byteLength;
            },
            write: (src, { at = 0 } = {}) => {
              backing.set(src, at);
              return src.byteLength;
            },
            flush: () => {
              flushed += 1;
            },
            close: () => {},
          };
        },
      };
    },
  };

  const disk1 = await createOpfsDiskBackend("data.img", {
    initialBytes: new Uint8Array(1024),
    dirHandle: mockDirHandle,
  });
  assert.equal(disk1.kind, "opfs-sync");
  disk1.writeThrough(512, new TextEncoder().encode("OPFS_OK"));
  disk1.flush();
  disk1.close();
  assert.ok(flushed >= 2);

  // Reopen from same OPFS backing (reboot)
  const disk2 = await createOpfsDiskBackend("data.img", { dirHandle: mockDirHandle });
  assert.equal(new TextDecoder().decode(disk2.buffer.subarray(512, 519)), "OPFS_OK");
  disk2.close();
});

test("createIdbDiskBackend persists across reloads via IndexedDB", async () => {
  const store = new Map();
  const mockIdb = {
    open() {
      const req = { result: null, onupgradeneeded: null, onsuccess: null, onerror: null };
      const db = {
        objectStoreNames: { contains: () => true },
        createObjectStore() {},
        close() {},
        transaction() {
          const tx = { oncomplete: null, onerror: null };
          tx.objectStore = () => ({
            get(k) {
              const r = { result: store.get(k), onsuccess: null, onerror: null };
              queueMicrotask(() => r.onsuccess?.());
              return r;
            },
            put(val, k) {
              store.set(k, val);
              queueMicrotask(() => tx.oncomplete?.());
            },
          });
          return tx;
        },
      };
      req.result = db;
      queueMicrotask(() => req.onsuccess?.());
      return req;
    },
  };

  const d1 = await createIdbDiskBackend("moon-linux", "kwdata", {
    initialBytes: new Uint8Array(1024),
    indexedDBImpl: mockIdb,
  });
  assert.equal(d1.kind, "indexeddb");
  d1.writeThrough(0, new TextEncoder().encode("IDB_OK"));
  await d1.flushAsync();
  d1.close();

  const d2 = await createIdbDiskBackend("moon-linux", "kwdata", {
    indexedDBImpl: mockIdb,
  });
  assert.equal(new TextDecoder().decode(d2.buffer.subarray(0, 6)), "IDB_OK");
  d2.close();
});

test("createJspiSwitchHost and loadSplitAotModule wire split ESM chunks and task switching", async () => {
  let forked = null;
  const switcher = createJspiSwitchHost({
    onFork: (prev, next) => {
      forked = { prev, next };
      // Yield back from child task 200 to main task 100
      return switcher.switchTo(next, prev, 0, 1);
    },
  });
  const resumedFrom = await switcher.switchTo(100n, 200n, 1, 0);
  assert.deepEqual(forked, { prev: 100n, next: 200n });
  assert.equal(resumedFrom, 200n);
  assert.equal(switcher.switchCount, 2);

  // Verify loadSplitAotModule wires split chunks + kwblk
  const rt = { fn_sig_0: new Array(2) };
  const fakeSplit = {
    chunks: {
      chunk_000: { f_0: (r, x) => x * 2 },
      chunk_001: { f_1: (r, x) => r.fn_sig_0[0](r, x) + 1 },
    },
    registerAll(targetRt) {
      targetRt.fn_sig_0[0] = fakeSplit.chunks.chunk_000.f_0;
      targetRt.fn_sig_0[1] = fakeSplit.chunks.chunk_001.f_1;
    },
  };
  const host = await loadSplitAotModule({
    splitModule: fakeSplit,
    rt,
    disks: [{ label: "kwdata", backend: createMemoryDiskBackend(new Uint8Array(512)) }],
  });
  assert.equal(rt.fn_sig_0[1](rt, 21), 43);
  assert.equal(host.kwblk.disks.length, 1);
  assert.equal(typeof host.hostBindings.unkernel_wasm_driver_block_submit, "function");
});

test("selectBestDiskBackend and runAotHostDiagnostics verify persistence toggle and round-trip", async () => {
  const memBackend = await selectBestDiskBackend({
    preferred: "auto",
    initialBytes: new Uint8Array(1024),
    env: {},
  });
  assert.equal(memBackend.kind, "memory");

  const diagOff = await runAotHostDiagnostics({
    persistEnabled: false,
    preferredBackend: "opfs",
    env: {},
  });
  assert.equal(diagOff.ok, true);
  assert.equal(diagOff.kwdata.persistEnabled, false);
  assert.equal(diagOff.kwdata.activeBackend, "memory");
  assert.equal(diagOff.kwdata.roGuardOk, true);
  assert.equal(diagOff.kwdata.roundTripOk, true);
  assert.equal(diagOff.switcher.roundTripOk, true);
});

test("createVsockHost streams moon-crc32 (1001), moon-info (1002), moon-rle (1003), and wires loadSplitAotModule", async () => {
  const mem = new Uint8Array(65536);
  const dv = new DataView(mem.buffer);
  const irqAddr = 16;
  const hdrAddr = 64;
  const dataAddr = 128;
  const rxAddr = 512;

  const writeHdr = (srcPort, dstPort, len, op, flags = 0) => {
    mem.fill(0, hdrAddr, hdrAddr + 44);
    dv.setInt32(hdrAddr + 16, srcPort, true);
    dv.setInt32(hdrAddr + 20, dstPort, true);
    dv.setInt32(hdrAddr + 24, len, true);
    dv.setUint16(hdrAddr + 28, 1, true);
    dv.setUint16(hdrAddr + 30, op, true);
    dv.setInt32(hdrAddr + 32, flags, true);
  };

  const vsock = createVsockHost();
  writeHdr(41000, 1001, 0, VSOCK_OP_REQUEST);
  assert.equal(vsock.send(mem, hdrAddr, 0, 0, irqAddr), 0);
  assert.notEqual(dv.getInt32(irqAddr, true) & VSOCK_IRQ_BIT, 0);
  assert.equal(vsock.recv(mem, rxAddr, 256), 44);
  assert.equal(dv.getUint16(rxAddr + 30, true), VSOCK_OP_RESPONSE);

  const payload = new TextEncoder().encode("123456789");
  mem.set(payload, dataAddr);
  writeHdr(41000, 1001, payload.byteLength, VSOCK_OP_RW);
  vsock.send(mem, hdrAddr, dataAddr, payload.byteLength, irqAddr);
  vsock.recv(mem, rxAddr, 256); // credit update

  writeHdr(41000, 1001, 0, VSOCK_OP_SHUTDOWN, VSOCK_SHUTDOWN_SEND);
  vsock.send(mem, hdrAddr, 0, 0, irqAddr);
  const n = vsock.recv(mem, rxAddr, 256);
  assert.equal(n, 44 + 9);
  assert.equal(new TextDecoder().decode(mem.subarray(rxAddr + 44, rxAddr + 44 + 9)), "cbf43926\n");
  vsock.recv(mem, rxAddr, 256); // shutdown

  // Verify loadSplitAotModule exposes vsock hostBindings
  const rt = { g_3: 16, fn_sig_0: [] };
  const host = await loadSplitAotModule({
    splitModule: { chunks: {}, registerAll() {} },
    rt,
  });
  assert.equal(typeof host.hostBindings.unkernel_wasm_driver_vsock_send, "function");
  assert.equal(typeof host.hostBindings.unkernel_wasm_driver_vsock_recv, "function");
});

test("getWasm2MoonHostApi + createWasm2MoonModule run with zero globalThis.WebAssembly access while leaving native WebAssembly untouched", async () => {
  const hostApi = installWasm2MoonRuntime();
  assert.equal(hostApi, getWasm2MoonHostApi());

  // Temporarily trap globalThis.WebAssembly to prove zero WebAssembly API access
  const origDesc = Object.getOwnPropertyDescriptor(globalThis, "WebAssembly");
  Object.defineProperty(globalThis, "WebAssembly", {
    configurable: true,
    get() {
      throw new Error("globalThis.WebAssembly must not be accessed in Wasm-less unkernel path");
    },
  });

  try {
    const customBytes = new TextEncoder().encode("console=ttyS0");
    const mod = createWasm2MoonModule({
      splitIndex: {
        EXPORTS: { _start: ["fn_sig_0", 0] },
        GLOBAL_EXPORTS: { wasm_host_irqs: "g_irq" },
        createRuntime({ memory, host }) {
          return {
            memory,
            host,
            g_irq: 1024,
            fn_sig_0: [
              async (rt) => {
                return await rt.host.unkernel_wasm_switch_to(rt, 20, 22);
              },
            ],
          };
        },
        async initRuntime(rt) {
          return rt;
        },
      },
      customSections: { "unkernel.cmdline": customBytes },
      dataBin: new Uint8Array([1, 2, 3, 4]),
    });

    assert.ok(mod instanceof hostApi.Module);
    assert.ok(mod instanceof Wasm2MoonModule);

    const sections = hostApi.Module.customSections(mod, "unkernel.cmdline");
    assert.equal(sections.length, 1);
    assert.equal(new TextDecoder().decode(new Uint8Array(sections[0])), "console=ttyS0");
    assert.ok(hostApi.Module.imports(mod).some((i) => i.module === "env" && i.name === "memory"));
    assert.ok(hostApi.Module.exports(mod).some((e) => e.name === "_start" && e.kind === "function"));
    assert.ok(hostApi.Module.exports(mod).some((e) => e.name === "wasm_host_irqs" && e.kind === "global"));

    // Async suspending import + promising export + pure-JS Memory + Global work with zero WebAssembly
    const suspendingFn = new hostApi.Suspending(async (a, b) => {
      await new Promise((r) => setTimeout(r, 5));
      return a + b;
    });
    assert.ok(suspendingFn instanceof Wasm2MoonSuspending);

    const mem = new hostApi.Memory({ initial: 1, maximum: 2 });
    assert.ok(mem instanceof Wasm2MoonMemory);
    assert.equal(mem.buffer.byteLength, 65536);
    assert.equal(mem.grow(1), 1);
    assert.equal(mem.buffer.byteLength, 131072);

    const inst = await hostApi.instantiate(mod, {
      env: { memory: mem },
      unkernel: { wasm_switch_to: suspendingFn },
    });
    assert.ok(inst.exports.wasm_host_irqs instanceof hostApi.Global);
    assert.ok(inst.exports.wasm_host_irqs instanceof Wasm2MoonGlobal);
    assert.equal(inst.exports.wasm_host_irqs.value, 1024);

    const start = hostApi.promising(inst.exports._start);
    assert.equal(await start(), 42);

    // Inline Wasm probes (e.g. unkernel SIMD/JIT) fail cleanly without touching globalThis.WebAssembly
    assert.equal(hostApi.validate(new Uint8Array([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])), false);
    assert.throws(() => new hostApi.Module(new Uint8Array([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])), TypeError);
    assert.throws(() => new hostApi.Instance(mod, {}), hostApi.RuntimeError);
  } finally {
    if (origDesc) {
      Object.defineProperty(globalThis, "WebAssembly", origDesc);
    }
  }

  // Real WebAssembly.Module continues to work completely untouched (no monkey-patching!)
  const tinyWasm = new Uint8Array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f,
    0x03, 0x02, 0x01, 0x00,
    0x07, 0x05, 0x01, 0x01, 0x66, 0x00, 0x00,
    0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b,
  ]);
  const realMod = await WebAssembly.compile(tinyWasm);
  assert.deepEqual(WebAssembly.Module.exports(realMod), [{ name: "f", kind: "function" }]);
  const realInst = await WebAssembly.instantiate(realMod, {});
  assert.equal(realInst.exports.f(), 42);
});

test("generic IMPORTS routing supports arbitrary GPU/wasm-bindgen namespaces (wbg, virgl)", async () => {
  const hostApi = installWasm2MoonRuntime();

  const calls = [];
  const mod = createWasm2MoonModule({
    splitIndex: {
      ASYNC_MODE: false,
      IMPORTS: [
        ["wbg", "__wbg_submit_gpu", "wbg___wbg_submit_gpu"],
        ["virgl_host", "gl_tex_sub_image_2d", "virgl_host_gl_tex_sub_image_2d"],
      ],
      EXPORTS: { run_gpu: ["fn_sig_0", 0] },
      GLOBAL_EXPORTS: {},
      createRuntime({ memory, host }) {
        return {
          mem: { data: memory ? new Uint8Array(memory.buffer) : new Uint8Array(65536) },
          host,
          fn_sig_0: [
            (rt, cmdId) => {
              const a = rt.host.wbg___wbg_submit_gpu(rt, cmdId);
              const b = rt.host.virgl_host_gl_tex_sub_image_2d(rt, cmdId, 256);
              return a + b;
            },
          ],
        };
      },
    },
  });

  const reflectedImports = hostApi.Module.imports(mod);
  assert.ok(reflectedImports.some((i) => i.module === "wbg" && i.name === "__wbg_submit_gpu"));
  assert.ok(reflectedImports.some((i) => i.module === "virgl_host" && i.name === "gl_tex_sub_image_2d"));

  const inst = await instantiateWasm2MoonModule(mod, {
    wbg: {
      __wbg_submit_gpu(cmdId) {
        calls.push(["wbg", cmdId]);
        return cmdId * 10;
      },
    },
    virgl_host: {
      gl_tex_sub_image_2d(cmdId, size) {
        calls.push(["virgl", cmdId, size]);
        return size;
      },
    },
  });

  assert.equal(inst.exports.run_gpu(7), 326);
  assert.deepEqual(calls, [
    ["wbg", 7],
    ["virgl", 7, 256],
  ]);
});

test("SMP SharedArrayBuffer instantiation preserves live memory when initData=false and copyFromGuestMemory returns non-shared ArrayBuffer", async () => {
  installWasm2MoonRuntime();

  const sharedMem = new Wasm2MoonMemory({ initial: 1, maximum: 2, shared: true });
  assert.ok(sharedMem.buffer instanceof SharedArrayBuffer);

  const sharedI32 = new Int32Array(sharedMem.buffer);
  Atomics.store(sharedI32, 0, 0x12345678);

  const dataBin = new Uint8Array([0xaa, 0xbb, 0xcc, 0xdd]);
  let receivedInitData = null;

  const secondaryMod = createWasm2MoonModule({
    initData: false,
    dataBin,
    splitIndex: {
      ASYNC_MODE: false,
      MEM_SHARED: true,
      EXPORTS: { atomic_inc: ["fn_sig_0", 0] },
      GLOBAL_EXPORTS: {},
      createRuntime({ memory, host, dataBin: bin, initData = true }) {
        receivedInitData = initData;
        const memData = new Uint8Array(memory.buffer);
        if (initData && bin) {
          memData.set(bin, 0);
        }
        const i32 = new Int32Array(memData.buffer);
        return {
          mem: { data: memData },
          host,
          fn_sig_0: [
            (_rt, delta) => Atomics.add(i32, 0, delta) | 0,
          ],
        };
      },
    },
  });

  const secondaryInst = await instantiateWasm2MoonModule(secondaryMod, {
    env: { memory: sharedMem },
  });
  assert.equal(receivedInitData, false);
  assert.equal(secondaryInst.exports.memory, sharedMem);
  // Live memory was NOT overwritten by dataBin
  assert.equal(Atomics.load(sharedI32, 0), 0x12345678);
  assert.equal(secondaryInst.exports.atomic_inc(2), 0x12345678);
  assert.equal(Atomics.load(sharedI32, 0), 0x1234567a);

  // copyFromGuestMemory returns a non-shared ArrayBuffer copy safe for WebGL2/WebGPU uploads
  const uploadBytes = copyFromGuestMemory(sharedMem, 0, 4);
  assert.ok(uploadBytes instanceof Uint8Array);
  assert.ok(uploadBytes.buffer instanceof ArrayBuffer);
  assert.equal(uploadBytes.buffer instanceof SharedArrayBuffer, false);
  assert.equal(new DataView(uploadBytes.buffer).getInt32(0, true), 0x1234567a);
});

test("createWasm2MoonKernelDescriptor and instantiateWasm2MoonKernel support structured-cloneable SMP worker bootstrap without WebAssembly", async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "moon-linux-smp-"));
  try {
    await fs.writeFile(path.join(tmpDir, "data.bin"), new Uint8Array([9, 8, 7, 6]));
    await fs.writeFile(
      path.join(tmpDir, "index.mjs"),
      `export const ASYNC_MODE = false;
export const MEM_SHARED = true;
export const IMPORTS = [["env", "cpu_id", "env_cpu_id"]];
export const EXPORTS = { boot_ap: ["fn_sig_0", 0] };
export const GLOBAL_EXPORTS = {};
export function createRuntime({ memory, host, dataBin, initData = true }) {
  const memData = memory ? new Uint8Array(memory.buffer) : new Uint8Array(65536);
  if (initData && dataBin) memData.set(dataBin, 0);
  return {
    mem: { data: memData },
    host,
    fn_sig_0: [(rt) => rt.host.env_cpu_id(rt) + memData[0]],
  };
}
`,
    );

    const baseUrl = pathToFileURL(tmpDir + path.sep).href;
    const desc = createWasm2MoonKernelDescriptor(baseUrl, { initData: false });
    // Descriptor must be plain structured-cloneable JSON data (safe for postMessage)
    const cloned = structuredClone(desc);
    assert.deepEqual(cloned, {
      kind: "wasm2moon-split-esm",
      baseUrl,
      initData: false,
    });

    const sharedMem = new Wasm2MoonMemory({ initial: 1, maximum: 2, shared: true });
    new Uint8Array(sharedMem.buffer)[0] = 40;

    const inst = await instantiateWasm2MoonKernel(cloned, {
      env: {
        memory: sharedMem,
        cpu_id: () => 2,
      },
    });
    // Because initData=false, byte 0 stays 40 (not overwritten by data.bin's 9)
    assert.equal(inst.exports.boot_ap(), 42);
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test("ASYNC_EXPORTS keeps sync exports synchronous and compatible with wasm2MoonPromising", async () => {
  installWasm2MoonRuntime();
  const mod = createWasm2MoonModule({
    splitIndex: {
      ASYNC_MODE: true,
      ASYNC_EXPORTS: ["async_fn"],
      IMPORTS: [],
      EXPORTS: {
        sync_fn: ["fn_sig_0", 0],
        async_fn: ["fn_sig_0", 1],
      },
      GLOBAL_EXPORTS: {},
      createRuntime({ memory, host }) {
        return {
          mem: { data: memory ? new Uint8Array(memory.buffer) : new Uint8Array(65536) },
          host,
          fn_sig_0: [
            (_rt, x) => x * 2,
            async (_rt, x) => x + 10,
          ],
        };
      },
    },
  });
  const inst = await instantiateWasm2MoonModule(mod, {});
  const syncVal = inst.exports.sync_fn(21);
  assert.equal(syncVal instanceof Promise, false);
  assert.equal(syncVal, 42);

  // Wrapping sync wasm2moon export with wasm2MoonPromising must return a Promise
  const promisedSync = wasm2MoonPromising(inst.exports.sync_fn);
  assert.equal(await promisedSync(21), 42);

  // Async export returns Promise
  const asyncRes = inst.exports.async_fn(32);
  assert.equal(asyncRes instanceof Promise, true);
  assert.equal(await asyncRes, 42);
});
