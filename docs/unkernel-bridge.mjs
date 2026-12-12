// Real Linux 7.x bridge for `moon-linux`, powered by `wasm2moon` Async Split-ESM.
// Uses the pinned same-origin `unkernel` JS host drivers (serial, block, vsock, 9p, net, shm)
// with the `wasm2moon`-transpiled Pure MoonBit -> Async Split-ESM kernel (`./vendor/wasm2moon-kernel/`),
// so `unkernel.wasm` is NOT executed in the browser and WebAssembly JSPI is NOT required.

import { executeMoonSql, runSqlBenchmark, BENCH_WORKLOADS } from "./moon-sql-runtime.mjs";
import { createMoonNodeCommands } from "./moon-node-runtime.mjs";
import { installWasm2MoonRuntime, loadWasm2MoonKernel } from "./aot-host.mjs";

const vendor = new URL("./vendor/unkernel/", import.meta.url);
const wasm2moonKernelDir = new URL("./vendor/wasm2moon-kernel/", import.meta.url);

let sdkPromise = null;
let kernelPromise = null;
let activeVm = null;
let activeDropFs = null;
let booting = false;

async function readAllStream(readable) {
  const reader = readable.getReader();
  const chunks = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value) {
      chunks.push(value);
      total += value.byteLength;
      if (total > 16 * 1024 * 1024) {
        await reader.cancel();
        throw new Error("Input exceeds 16 MiB");
      }
    }
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.byteLength;
  }
  return out;
}

export async function loadUnkernelSdk() {
  installWasm2MoonRuntime();
  if (sdkPromise) return sdkPromise;
  const source = new URL("dist/web.mjs", vendor);
  sdkPromise = import(source).then((sdk) => ({ sdk, source: "./vendor/unkernel/dist/web.mjs" }));
  return sdkPromise;
}

export async function loadMoonLinuxKernel() {
  installWasm2MoonRuntime();
  if (kernelPromise) return kernelPromise;
  kernelPromise = loadWasm2MoonKernel(wasm2moonKernelDir).catch((err) => {
    kernelPromise = null;
    throw err;
  });
  return kernelPromise;
}

async function startKernel({
  distroName = "none",
  memoryMiB = 256,
  snapshotBytes = null,
  moonHandlers = {},
  extraCommands = {},
  enableDropMount = false,
  initialDropFiles = null,
  net = null,
  onOutput = () => {},
  onStatus = () => {},
  onTrace = () => {},
  onSqlResult = () => {},
}, publish = () => {}) {
  if (typeof BigInt !== "function") {
    throw new Error("Browser does not support BigInt (required for 64-bit Linux kernel execution)");
  }

  onStatus("Loading wasm2moon Linux 7.x kernel (Split-ESM)...");
  const [{ sdk, source }, kernel] = await Promise.all([
    loadUnkernelSdk(),
    loadMoonLinuxKernel(),
  ]);
  onTrace({
    layer: "host",
    title: "wasm2moon Kernel & Host Drivers Loaded",
    detail: `kernel=./vendor/wasm2moon-kernel/ (Async Split-ESM, no JSPI), drivers=${source}`,
  });

  const decoder = new TextDecoder();

  // Real Linux commands wired over AF_VSOCK to MoonBit (`demo.mjs` + `duckdb.mbt/engine`)!
  const commands = {
    "moon-crc32": async (ctx) => {
      const t0 = performance.now();
      let hashMs = 0;
      let totalBytes = 0;
      let out;

      if (
        typeof moonHandlers.crc32Init === "function" &&
        typeof moonHandlers.crc32Update === "function" &&
        typeof moonHandlers.crc32Finish === "function"
      ) {
        let state = moonHandlers.crc32Init();
        const reader = ctx.stdin.getReader();
        try {
          while (true) {
            const { done, value } = await reader.read();
            if (done) break;
            if (value && value.byteLength > 0) {
              const th = performance.now();
              state = moonHandlers.crc32Update(state, value);
              hashMs += performance.now() - th;
              totalBytes += value.byteLength;
              if (totalBytes > 1024 ** 3) {
                await reader.cancel();
                throw new Error("CRC32 input exceeds 1 GiB");
              }
            }
          }
        } finally {
          reader.releaseLock();
        }
        out = moonHandlers.crc32Finish(state, totalBytes);
      } else {
        const input = await readAllStream(ctx.stdin);
        totalBytes = input.byteLength;
        const th = performance.now();
        out = moonHandlers.crc32Bytes(input);
        hashMs = performance.now() - th;
      }

      const totalMs = performance.now() - t0;
      const ipcMs = Math.max(0, totalMs - hashMs);
      onTrace({
        layer: "moonbit",
        title: `Linux PID ${ctx.pid} → moon-crc32 (Streaming ParavirtOffload)`,
        detail: `${totalBytes} B | total ${totalMs.toFixed(2)} ms (MoonBit hash ${hashMs.toFixed(2)} ms, I/O ${ipcMs.toFixed(2)} ms)`,
      });
      return out + "\n";
    },
    "moon-rle": async (ctx) => {
      const t0 = performance.now();
      const input = await readAllStream(ctx.stdin);
      const out = moonHandlers.rleBytes(input);
      const ms = (performance.now() - t0).toFixed(2);
      onTrace({
        layer: "moonbit",
        title: `Linux PID ${ctx.pid} → moon-rle (ParavirtOffload)`,
        detail: `${input.byteLength} bytes compressed in ${ms} ms`,
      });
      return out + "\n";
    },
    "moon-wasm": async (ctx) => {
      const t0 = performance.now();
      const out = moonHandlers.runWasmPod();
      const ms = (performance.now() - t0).toFixed(2);
      onTrace({
        layer: "wasm",
        title: `Linux PID ${ctx.pid} → moon-wasm (binfmt_wasm)`,
        detail: `Direct WebAssembly.Instance finished in ${ms} ms`,
      });
      return out + "\n";
    },
    "moon-sql": async (ctx) => {
      const t0 = performance.now();
      let stdinText = "";
      if (!ctx.isTTY?.stdin && ctx.stdin) {
        const input = await readAllStream(ctx.stdin);
        stdinText = decoder.decode(input);
      }
      const res = await executeMoonSql(ctx.args || [], stdinText);
      const totalMs = performance.now() - t0;
      onTrace({
        layer: "moonbit",
        title: `Linux PID ${ctx.pid} → moon-sql (duckdb.mbt/engine)`,
        detail: `in=${res.inputRows} rows | out=${res.json?.row_count ?? 0} rows | engine ${res.ms.toFixed(2)} ms (total ${totalMs.toFixed(2)} ms)`,
      });
      onSqlResult({
        pid: ctx.pid,
        args: ctx.args || [],
        sql: res.opts.sql,
        inputRows: res.inputRows,
        ms: res.ms,
        totalMs,
        result: res.json,
      });
      // The SDK maps a rejected host command to stderr + exit 1, whereas
      // returning an error message as a string would tell sh it succeeded.
      if (!res.json?.ok) throw new Error(res.json?.error || res.text);
      return res.text + "\n";
    },
    "moon-sql-bench": async (ctx) => {
      const t0 = performance.now();
      const kindArg = (ctx.args?.[0] || "topn").toLowerCase();
      const nRows = Number(ctx.args?.[1] ?? 20000);
      const matched = BENCH_WORKLOADS.find((w) => w.key === kindArg || String(w.id) === kindArg);
      if (!matched || !Number.isInteger(nRows) || nRows < 100 || nRows > 200000 || ctx.args.length > 2) {
        throw new Error("Usage: moon-sql-bench [topn|hashjoin|groupby] [100..200000]");
      }
      const b = await runSqlBenchmark({ kindId: matched.id, nRows });
      const totalMs = performance.now() - t0;
      onTrace({
        layer: "wasm",
        title: `Linux PID ${ctx.pid} → moon-sql-bench (${matched.key}, ${nRows} rows)`,
        detail: `JS ${b.jsMs.toFixed(2)} ms vs Wasm ${b.wasmMs.toFixed(2)} ms (${b.speedup.toFixed(2)}x) | total ${totalMs.toFixed(2)} ms`,
      });
      const lines = [
        `Workload : ${matched.label}`,
        `Rows     : ${nRows}`,
        `Host JS  : ${b.jsMs.toFixed(2)} ms (${b.jsResult?.row_count ?? 0} rows)`,
        `Wasm     : ${b.wasmMs.toFixed(2)} ms (${b.wasmRows} rows, module_cached=${b.wasmCached})`,
        `Speedup  : Wasm is ${b.speedup.toFixed(2)}x vs JS`,
      ];
      return lines.join("\n") + "\n";
    },
    ...createMoonNodeCommands({ onTrace }),
    ...extraCommands,
  };

  const opts = { kernel, memoryMiB, shm: true, commands };
  if (net) opts.net = net;
  const dropFs = enableDropMount ? new sdk.MemoryFs(initialDropFiles || {}) : null;
  if (dropFs) {
    opts.mounts = { "/mnt/drop": dropFs };
  }

  if (distroName === "alpine") {
    onStatus(`Downloading ${distroName} rootfs image...`);
    const response = await fetch(new URL("alpine.erofs", vendor));
    if (!response.ok) throw new Error(`Alpine image unavailable (HTTP ${response.status})`);
    const bytes = new Uint8Array(await response.arrayBuffer());
    opts.distro = new sdk.BaseDisk({
      size: bytes.byteLength,
      identity: "alpine-dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a",
      read: (offset, length) => bytes.subarray(offset, offset + length),
    });
  }
  if (snapshotBytes) {
    onStatus(`Restoring snapshot (${(snapshotBytes.byteLength / 1048576).toFixed(1)} MiB)...`);
    opts.restore = sdk.decodeSnapshot(snapshotBytes);
  }

  const t0 = performance.now();
  onStatus("Booting real Linux 7.x kernel via wasm2moon Split-ESM...");
  const vm = await sdk.createKernel(opts);
  try {
    const outDecoder = new TextDecoder();
    if (typeof vm.onOutput === "function") {
      vm.onOutput((bytes) => {
        onOutput(outDecoder.decode(bytes, { stream: true }));
      });
    }

    // createKernel starts command registration and 9P mounts asynchronously.
    // Unlike serial write(), exec() waits for both SDK gates. Don't publish
    // the console until the guest can resolve every registered command.
    const ready = await vm.exec("/bin/sh", ["-c",
      'for name do command -v "$name" >/dev/null || exit 1; done',
      "check-commands", ...Object.keys(commands)]);
    if (ready.exitCode !== 0) throw new Error(ready.stderr || "Guest commands unavailable");
    publish(vm, dropFs);
    const bootMs = (performance.now() - t0).toFixed(0);
    onStatus(`Linux 7.x running via wasm2moon (${bootMs} ms)`);
    onTrace({
      layer: "linux",
      title: `Real Linux 7.x Kernel Booted via wasm2moon (${bootMs} ms)`,
      detail: `engine=wasm2moon-split-esm, distro=${distroName}, memory=${memoryMiB} MiB, commands: ${Object.keys(commands).join(", ")}${enableDropMount ? ", mount=/mnt/drop" : ""}`,
    });
    return vm;
  } catch (err) {
    vm.stop();
    await vm.exited;
    throw err;
  }
}

// Independent VMs never take ownership of the singleton console or drop mount.
export async function createLinuxVm({ name = "linux", memoryMiB = 96,
  onStatus = () => {}, onTrace = () => {}, ...options } = {}) {
  const vm = await startKernel({ ...options, memoryMiB,
    onStatus: (message) => onStatus(`[${name}] ${message}`),
    onTrace: (event) => onTrace({ ...event, title: `[${name}] ${event.title}` }),
  });
  let running = true;
  void vm.exited.then(() => { running = false; });
  return {
    name, vm,
    write(line) {
      if (!running) return false;
      vm.write(line.endsWith("\n") ? line : line + "\n");
      return true;
    },
    async stop() {
      if (running) { running = false; vm.stop(); }
      await vm.exited;
    },
  };
}

export async function bootRealLinux(options = {}) {
  if (booting) throw new Error("Linux boot already in progress");
  booting = true;
  try {
    const oldVm = activeVm;
    activeVm = null;
    activeDropFs = null;
    if (oldVm) await oldVm.stop();

    return await startKernel(options, (vm, dropFs) => {
      activeVm = vm;
      activeDropFs = dropFs;
      void vm.exited.then(() => {
        if (activeVm === vm) {
          activeVm = null;
          activeDropFs = null;
        }
      });
    });
  } finally {
    booting = false;
  }
}

export function isLinuxBooted() {
  return activeVm !== null;
}

export function writeLinux(line) {
  if (!activeVm || typeof activeVm.write !== "function") return false;
  activeVm.write(line.endsWith("\n") ? line : line + "\n");
  return true;
}

export function writeLinuxRaw(str) {
  if (!activeVm || typeof activeVm.write !== "function") return false;
  activeVm.write(str);
  return true;
}

export function writeDropFile(name, content) {
  if (!activeDropFs) return false;
  const clean = "/" + String(name).replace(/^\/+/, "");
  activeDropFs.writeFile(clean, content);
  return true;
}

export function removeDropFile(name) {
  if (!activeDropFs) return false;
  const clean = "/" + String(name).replace(/^\/+/, "");
  activeDropFs.rm(clean, { force: true });
  return true;
}

export async function snapshotLinux() {
  if (!activeVm || typeof activeVm.snapshot !== "function") {
    throw new Error("Linux VM is not booted");
  }
  const { sdk } = await loadUnkernelSdk();
  return sdk.encodeSnapshot(await activeVm.snapshot());
}
