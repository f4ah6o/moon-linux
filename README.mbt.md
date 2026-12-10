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
