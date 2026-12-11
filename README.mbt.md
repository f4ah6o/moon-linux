# moon-linux

A portable Linux machine library in MoonBit designed around the `unkernel` architecture (`Linux 7.x` compiled to WebAssembly + `kwemu` AArch64 user space), optimized for **zero-install browser & server portability** without sacrificing speed.

## Architecture (1 + 3 Hybrid Acceleration)

To overcome the CPU-bound emulation overhead of `unkernel` in browsers and portable environments, `moon-linux` combines two zero-emulation fast paths on top of a real Linux VFS/network/OCI layer:

1. **Paravirtualized Offload (`offload/`, `shm/`)**:
   - Routes CPU-heavy operations (CRC32, FNV-1a, compression, host-mounted MoonBit functions) over the `kwshm` shared memory ring buffer (`MWSH` frame protocol) directly to the host runtime.
2. **`binfmt_wasm` Direct Execution (`binfmt/`, `engine/`)**:
   - Classifies executables on `exec` by magic header (`\0asm` vs `\x7fELF` AArch64 vs `#!` shebang).
   - AArch64 ELF binaries route through `kwemu` for full distribution compatibility (Alpine/Debian).
   - WebAssembly binaries bypass `kwemu` completely and execute directly on the host Wasm runtime (`DirectWasm`), sharing the same VFS and network namespace.

## Packages

- `shm/`: `kwshm` linear memory region, snapshot/restore, and 16-byte LE frame codec.
- `fs/`: `Vfs` trait, `MemFs`, `OverlayFs` (copy-on-write + whiteouts), and `HostDir` (path-traversal confined mount).
- `net/`: In-process virtual switch (`Network`), service discovery by name/alias, and zero-trust `NetPolicy` (`Isolated` by default).
- `offload/`: `OffloadRegistry`, `HostProgram` mounts, CRC32, FNV-1a, and RLE stream codecs.
- `binfmt/`: `detect_format` (ELF AArch64 / Wasm / Shebang) and `BinfmtWasmRegistry`.
- `oci/`: `linux/arm64` platform validation, layer assembly, and `.mimg` (`MOCI`) single-binary serialization (`save` / `read`).
- `engine/`: `KernelEngine` trait, `PortableEngine`, and target-specific bridges (`engine_js.mbt` for JSPI, `engine_native.mbt` for `wasm2c`).
- `vm/`: `Machine`, `Config`, `with_machine`, and `MachineSnapshot` (`snapshot` / `restore`).

## Quick Start

```bash
moon test
moon test --target js
moon test --target native
moon run cmd/main
```

## Benchmarks

[Alpine シェル実測比較：moon-linux・unkernel・go-linux](docs/benchmarks/README.md)

## Browser demo

Browse the [GitHub Pages demo catalog](https://f4ah6o.github.io/moon-linux/).
The [two-VM streaming simulator](https://f4ah6o.github.io/moon-linux/stream-sim.html)
boots separate sender and receiver guests. On supported browsers it encodes
the studio canvas, a selected local video, or an opt-in camera feed with
MediaRecorder and plays received chunks via Media Source Extensions. The link
is simulated locally; the live SQL statistics are not a network speed test.
For the original guest shell, open the [Linux console](https://f4ah6o.github.io/moon-linux/console.html)
in a browser with WebAssembly JSPI. Boot the base shell or Alpine and run:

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
from trusted image producers. This project does not translate ELF files itself.
On the JS target, small Wasm modules with the supported imports and entrypoints
can run directly; this is not a general WASI runtime. The experimental JSPI
bridge is scaffolding, not a browser boot path. The Node.js Alpine smoke uses
the upstream SDK and does not depend on that bridge.
