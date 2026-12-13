# moon-linux

A portable Linux machine library and runtime in MoonBit built on **`f4ah6o/wasm2moon`** AOT transpilation (`Linux 7.x` `unkernel-up.wasm` -> Pure MoonBit multi-package source + `kwemu` AArch64 user space), targeting both **Native Pure MoonBit executables** and **Split-ESM Browser/Node.js hosts** while retaining the existing hybrid offload & GitHub Pages demo suite.

## Architecture (`wasm2moon` AOT + Hybrid Acceleration)

1. **`wasm2moon` AOT Kernel Pipeline (`aot/`, `cmd/aot-build/`, `deps/wasm2moon/`, `scripts/aot/`)**:
   - Integrates `f4ah6o/wasm2moon@0.1.0` directly as a MoonBit workspace dependency (`moon.mod` + `moon.work`).
   - Decodes and transpiles `unkernel-up.wasm` (or any WebAssembly module) directly in MoonBit into multi-package chunked MoonBit modules (`rt/`, `chunk_NNN/`, `boot/`, `data.bin`) plus a ready-to-build `cmd/boot/` native harness.
   - **Native target**: `scripts/aot/build_split_native.py` compiles each `chunk_NNN` independently to `.o` (`WASM2MOON_OPT=-O2`) and links a single native `moon-linux` binary with cooperative pthread task switching, write-through `kwblk` (`/dev/wda`, `/dev/wdb`), and Pure MoonBit `AF_VSOCK` host services (`1000:moon-echo`, `1001:moon-crc32`, `1002:moon-info`, `1003:moon-rle`).
   - **Browser / Node.js Split-ESM target**: `scripts/aot/build_split_js.py` compiles each `chunk_NNN` to standalone ESM modules (`_split_js/chunk_NNN.mjs`, `index.mjs`, `manifest.json`) loaded by `docs/aot-host.mjs` (`loadWasm2MoonKernel` / `loadWasm2MoonModule` / `loadSplitAotModule`, Async Split-ESM execution with no JSPI required, OPFS/IndexedDB `kwblk`, cooperative task switcher, and `createVsockHost`).
2. **Paravirtualized Offload (`offload/`, `shm/`)**:
   - Routes CPU-heavy operations (CRC32, FNV-1a, RLE compression, host-mounted MoonBit functions) over `kwshm` shared memory (`MWSH` frame protocol) and `AF_VSOCK` directly to the host runtime.
3. **`binfmt_wasm` Direct Execution (`binfmt/`, `engine/`)**:
   - Classifies executables on `exec` by magic header (`\0asm` vs `\x7fELF` AArch64 vs `#!` shebang).
   - AArch64 ELF binaries route through `kwemu` for full distribution compatibility (Alpine/Debian).
   - WebAssembly binaries bypass `kwemu` completely and execute directly on the host Wasm runtime (`DirectWasm`), sharing the same VFS and network namespace.

## Packages

- `aot/`: Integrated `f4ah6o/wasm2moon` AOT transpiler (`inspect_wasm`, `transpile_kernel`, `transpile_wasm_module`), Pure MoonBit `VsockHost` (`1000..1003` + custom ports), portable `WasiBootState`, and `cmd/boot/` harness emitter.
- `cmd/aot-build/`: Native CLI that transpiles `unkernel-up.wasm` (or any `.wasm`) into a complete Pure MoonBit project.
- `shm/`: `kwshm` linear memory region, snapshot/restore, and 16-byte LE frame codec.
- `fs/`: `Vfs` trait, `MemFs`, `OverlayFs` (copy-on-write + whiteouts), `HostDir` (path-traversal confined mount), and `KwBlkRegistry` (`kwblk` multi-disk write-through persistence).
- `net/`: In-process virtual switch (`Network`), service discovery by name/alias, and zero-trust `NetPolicy` (`Isolated` by default).
- `offload/`: `OffloadRegistry`, `HostProgram` mounts, streaming CRC32, FNV-1a, and RLE stream codecs.
- `binfmt/`: `detect_format` (ELF AArch64 / Wasm / Shebang) and `BinfmtWasmRegistry`.
- `oci/`: `linux/arm64` platform validation, layer assembly, and `.mimg` (`MOCI` v1/v2) single-binary serialization (`save` / `read`).
- `engine/`: `KernelEngine` trait, `PortableEngine`, and target-specific bridges (`engine_js.mbt` for JSPI, `engine_native.mbt` for guarded `mmap` linear memory).
- `vm/`: `Machine`, `Config`, `with_machine`, and `MachineSnapshot` (`snapshot` / `restore`).

## Quick Start

```bash
moon test
moon test --target js
moon test --target native
moon run cmd/main
```

### Build a `wasm2moon` AOT Linux Kernel (Native + Split-ESM JS)

```bash
# 1. Transpile unkernel-up.wasm into a Pure MoonBit project + cmd/boot harness
moon run cmd/aot-build --target native -- path/to/unkernel-up.wasm _build/kernel-aot

# 2. Build reproducible ext4 rootfs (disk.img, LABEL=kwroot) & persistent data (data.img, LABEL=kwdata)
python3 scripts/aot/make_kwroot.py path/to/initrd.bin _build/kernel-aot

# 3a. Native Pure MoonBit executable
WASM2MOON_OPT=-O2 python3 scripts/aot/build_split_native.py _build/kernel-aot

# 3b. Browser / Node.js Async Split-ESM bundle (replaces unkernel.wasm, no JSPI required)
python3 scripts/aot/build_split_js.py --async --wasm-custom-sections path/to/unkernel-up.wasm _build/kernel-aot _build/kernel-aot/_split_js
```

## Benchmarks

[Alpine シェル実測比較：moon-linux・unkernel・go-linux](docs/benchmarks/README.md)

## Browser demo

Browse the [GitHub Pages demo catalog](https://f4ah6o.github.io/moon-linux/).

All `moon-linux` browser Linux 7.x demos — including the [Linux console](https://f4ah6o.github.io/moon-linux/console.html),
`osquery`, `dedupe`, `drop-shell`, `explorer`, `stream-sim`, `sidebyside`, and the self-hosted upstream OSS
[unkernel.dev desktop UI](https://f4ah6o.github.io/moon-linux/unkernel/?net=0) (built from `pithings/unkernel/web` under MIT license) —
run their Linux 7.x kernel (`unkernel.wasm`, plus optional `unkernel-smp.wasm`), Wayland compositor (`wland.wasm`),
and GPU passthrough modules (`virgl.wasm`, `kwvk-naga.wasm`) **Wasm-less** via **`f4ah6o/wasm2moon` Split-ESM JavaScript**
(`docs/vendor/wasm2moon-*/`), without shipping those `.wasm` binaries to GitHub Pages and without requiring WebAssembly JSPI.
(For SDK compatibility, `docs/aot-host.mjs` wraps loaded Split-ESM modules in a minimal 8-byte empty `WebAssembly.Module` shim and `WebAssembly.Global` export wrappers; no Wasm kernel or compositor bytecode is executed.)

- **Intentional opt-in Wasm demos**: Two features intentionally run WebAssembly on demand:
  1. [Wasm vs Host JS SQL benchmark (`bench.html`)](https://f4ah6o.github.io/moon-linux/bench.html) and the `moon-sql-bench` guest command load `docs/moon-sql.wasm` to compare `duckdb.mbt/engine` (`--target wasm` vs `--target js`). All other demos run `moon-sql` purely on `--target js` (`docs/moon-sql.mjs`).
  2. The `moon-wasm` guest command runs a 41-byte sample `.wasm` module on the host via `binfmt_wasm` (it does not install a guest `binfmt_misc` handler).

The [Side by Side (Wasm-less) demo](https://f4ah6o.github.io/moon-linux/sidebyside.html)
adapts [michidk/sidebyside](https://github.com/michidk/sidebyside) (MIT / Apache-2.0) to run
Firefox, Chromium, Epiphany, Firefox ESR, and NetSurf side by side in the browser **without
executing any `.wasm` binaries**: both the Linux 7.x kernel (`unkernel.wasm`) and the Wayland
compositor (`wland.wasm`) are AOT-transpiled via `f4ah6o/wasm2moon` into Pure MoonBit Split-ESM
JavaScript, and nixpkgs NAR decompression uses pure-JavaScript `fzstd`. See
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for full third-party license and source notices.

The [Linux streaming server → browser live monitor (`stream-sim.html`)](https://f4ah6o.github.io/moon-linux/stream-sim.html)
boots a single Linux 7.x server (`eth0` `10.0.2.15`) that streams real IPv4/TCP (`:9001`, MSE)
and UDP (`:9002`, WebCodecs with PLI keyframe recovery) packets through a local bandwidth/latency/loss
shaper directly to the host browser (`10.0.2.2`), with optional zero-copy WebGPU presentation.
On supported browsers it encodes the studio canvas, a selected local video, or an opt-in camera feed.
The link is simulated locally; the live `duckdb.mbt` SQL statistics are not a network speed test.

In the [Linux console](https://f4ah6o.github.io/moon-linux/console.html), boot the base shell or Alpine and run:

```sh
printf 123456789 | moon-crc32
printf AAAAAA | moon-rle
moon-wasm
```

These are real Linux guest commands registered by unkernel. Stdin and results
cross AF_VSOCK; the handlers run in browser-side MoonBit. The trace displays
the guest PID. `moon-crc32` processes AF_VSOCK chunks as they arrive, without
assembling the full input; the available `/dev/kwshm` device is a separate
mechanism and is not the checksum command’s transport. `moon-wasm` asks the
host to run a sample Wasm module and reuses its compiled module; it does
not install a guest `binfmt_misc` handler. The page builds its JavaScript
from source and uses the pinned same-origin SDK and verified Alpine image.
It does not run Kubernetes.

## Real Alpine shell checks

The MoonBit demo above exercises the portable interfaces with test inputs;
its AArch64 result is a stub. To verify a real Alpine aarch64 shell separately
using the upstream [unkernel Node SDK](https://github.com/pithings/unkernel),
run from the checkout with Node.js 24+ (JSPI), npm, and network access to npm
and GitHub Releases:

```sh
./scripts/alpine/setup.sh
node scripts/alpine/smoke.mjs
```

Setup installs the lockfile-pinned runtime and fetches the matching Alpine
image. The SDK verifies the release manifest, and the smoke script also checks
the image against the SHA-256 pinned in this checkout. The default
image cache stays in the ignored scripts/alpine/.cache/ directory.
The smoke test boots the image with no guest network or host mounts, verifies
Alpine/aarch64, and asserts real shell output and exit codes. It does **not**
exercise the MoonBit runner. For an end-to-end check via MoonBit instead,
after setup run:

```sh
./scripts/alpine/moonbit-smoke.sh
```

This Node.js-only check builds the MoonBit JS target, reads the real
`/bin/sh` ELF from the pinned image into a MoonBit in-memory VFS, and runs it
through `PortableEngine.set_kwemu_runner`. It checks binary stdin, stdout,
stderr and both normal and nonzero exits. The runner checks that the requested
ELF matches the one in the guest image, and boots a fresh, network-disabled
guest per call. It is a smoke runner for the image's shell, not a general
VFS mount, an interactive VM or a browser/native backend.

## K3s feasibility probe (local Node.js)

After the Alpine setup, run:

```sh
node scripts/alpine/k3s-probe.mjs
```

The probe caches the official arm64 K3s binary (about 71 MiB), verifies its
pinned SHA-256, and runs it inside the pinned Alpine guest with 2 GiB of guest
memory. The API listens only on guest loopback. There is no host port or guest
external network. It checks the real Kubernetes API readiness and creates and
reads a ConfigMap. A fresh guest is used on every run.

This deliberately starts the control plane **without a node agent**. It does
not run Pods and is not a GitHub Pages demo. To reproduce the current blocker,
add `--node` to the command: the pinned kernel exposes only the
`pids` cgroup v2 controller and the real K3s node startup exits with
`failed to find cpu cgroup (v2)`. A node-capable kernel profile and an
actual preloaded Pod test are required before claiming workload support.

## K3s control-plane snapshot

Run **Build K3s control-plane snapshot** manually in GitHub Actions, or run
`node scripts/build-k3s-snapshot.mjs` after the Alpine setup above.
The builder checks the pinned offline K3s API, creates a synthetic ConfigMap,
takes a snapshot, then restores it and checks the same ConfigMap again before
saving an output file. The workflow attaches the compressed snapshot and its
SHA-256 to that run. Nothing is deployed to GitHub Pages. The snapshot uses
the matching pinned unkernel build and Alpine image and includes synthetic
cluster credentials; it is not a production backup or a Ready worker image.

## Embedded AOT cache and JS Wasm execution

MOCI v2 stores supplied AOT translations alongside OCI layers; v1 images remain
readable. The cache uses the executable path and ELF CRC32 to detect routine
changes. CRC32 is not a security or provenance check: only use AOT translations
from trusted image producers. On the JS target, small Wasm modules with the
supported imports and entrypoints can run directly; this is not a general WASI
runtime.
