// The guest has no host mounts, network backend, or access to the MoonBit VFS.
const vendor = new URL("./vendor/unkernel/", import.meta.url);
let vm = null;

export async function stopLinux() {
  const previous = vm;
  vm = null;
  if (previous) await previous.stop();
}

export async function bootLinux(alpine) {
  await stopLinux();
  if (typeof WebAssembly.Suspending !== "function") {
    throw new Error("This browser lacks WebAssembly JSPI. Try a current Chromium browser.");
  }
  const { BaseDisk, createKernel } = await import(new URL("dist/web.mjs", vendor));
  let distro;
  if (alpine) {
    const response = await fetch(new URL("alpine.erofs", vendor));
    if (!response.ok) throw new Error(`Alpine image unavailable (HTTP ${response.status}).`);
    const bytes = new Uint8Array(await response.arrayBuffer());
    distro = new BaseDisk({
      size: bytes.byteLength,
      identity: "alpine-dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a",
      read: (offset, length) => bytes.subarray(offset, offset + length),
    });
  }
  vm = await createKernel({
    kernel: new URL("dist/unkernel.wasm", vendor),
    distro,
    memoryMiB: alpine ? 256 : 128,
  });
  try {
    const guest = await execute(alpine ? "uname -sm && cat /etc/alpine-release" : "uname -sm");
    if (guest.exitCode !== 0 || !guest.stdout.includes("Linux aarch64")) {
      throw new Error("The guest did not pass its shell readiness check.");
    }
    return render(guest);
  } catch (error) {
    await stopLinux();
    throw error;
  }
}

async function execute(line) {
  if (!vm) throw new Error("Boot a Linux guest first.");
  return vm.exec("/bin/sh", ["-c", line], {
    signal: AbortSignal.timeout(10000),
    maxBuffer: 32768,
  });
}

function render(result) {
  return result.stdout + result.stderr + `[exit ${result.exitCode ?? "unknown"}]\n`;
}

export async function runLinux(line) {
  return render(await execute(line));
}

export async function measureGuestChecksum() {
  if (!vm) return null;
  const started = performance.now();
  // Fixed, bounded workload; no shell input is interpolated.
  const result = await execute("head -c 2097152 /dev/zero | cksum");
  const checksum = result.stdout.trim().match(/^(\d+)\s+2097152$/);
  if (result.exitCode !== 0 || !checksum) {
    throw new Error("The guest did not checksum exactly 2 MiB.");
  }
  return { ms: performance.now() - started, checksum: checksum[1] };
}
