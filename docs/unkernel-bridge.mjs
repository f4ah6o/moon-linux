// Real `unkernel` (Linux 7.x in WebAssembly) bridge for `moon-linux`.
// Uses the pinned same-origin SDK and registers real MoonBit
// host commands (`moon-crc32`, `moon-rle`, `moon-wasm`) inside the Linux guest via AF_VSOCK.

const vendor = new URL("./vendor/unkernel/", import.meta.url);

let sdkPromise = null;
let activeVm = null;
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
  if (sdkPromise) return sdkPromise;
  const source = new URL("dist/web.mjs", vendor);
  sdkPromise = import(source).then((sdk) => ({ sdk, source: "./vendor/unkernel/dist/web.mjs" }));
  return sdkPromise;
}

export async function bootRealLinux({
  distroName = "none",
  memoryMiB = 256,
  snapshotBytes = null,
  moonHandlers,
  onOutput = () => {},
  onStatus = () => {},
  onTrace = () => {},
}) {
  if (booting) return;
  booting = true;
  try {
    const oldVm = activeVm;
    activeVm = null;
    if (oldVm) await oldVm.stop();

    onStatus("Loading unkernel (Linux 7.x Wasm)...");
    const { sdk, source } = await loadUnkernelSdk();
    onTrace({ layer: "host", title: "SDK Loaded", detail: source });

    if (typeof sdk.checkSupport === "function") {
      const sup = await sdk.checkSupport();
      if (!sup.ok) {
        throw new Error(
          `Browser does not support unkernel: ${(sup.problems || []).join(", ")}`
        );
      }
    }

    // Real Linux commands wired over AF_VSOCK to MoonBit (`demo.mjs`)!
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
          // Zero-concatenation streaming path: hash each chunk as it arrives from AF_VSOCK.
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
          detail: `${totalBytes} B | total ${totalMs.toFixed(2)} ms (MoonBit hash ${hashMs.toFixed(2)} ms, I/O and other overhead ${ipcMs.toFixed(2)} ms)`,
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
    };

    const opts = { memoryMiB, shm: true, commands };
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
    onStatus("Booting real Linux 7.x kernel in WebAssembly...");
    const vm = await sdk.createKernel(opts);
    activeVm = vm;
    void vm.exited.then(() => { if (activeVm === vm) activeVm = null; });

    const decoder = new TextDecoder();
    if (typeof vm.onOutput === "function") {
      vm.onOutput((bytes) => {
        onOutput(decoder.decode(bytes, { stream: true }));
      });
    }

    const bootMs = (performance.now() - t0).toFixed(0);
    onStatus(`Linux 7.x running (${bootMs} ms)`);
    onTrace({
      layer: "linux",
      title: `Real Linux 7.x Kernel Booted (${bootMs} ms)`,
      detail: `distro=${distroName}, memory=${memoryMiB} MiB, shm device enabled, registered commands: moon-crc32, moon-rle, moon-wasm`,
    });
    return vm;
  } finally {
    booting = false;
  }
}

export function writeLinux(line) {
  if (!activeVm || typeof activeVm.write !== "function") return false;
  activeVm.write(line.endsWith("\n") ? line : line + "\n");
  return true;
}

export async function snapshotLinux() {
  if (!activeVm || typeof activeVm.snapshot !== "function") {
    throw new Error("Linux VM is not booted");
  }
  const { sdk } = await loadUnkernelSdk();
  return sdk.encodeSnapshot(await activeVm.snapshot());
}
