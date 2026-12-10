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