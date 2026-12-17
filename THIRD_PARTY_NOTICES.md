# Third-Party Notices

This repository (`f4ah6o/moon-linux`, licensed under the Apache License, Version 2.0) incorporates, adapts, or stages at build time the following third-party open-source components. All copyright, license, and source-availability notices are preserved below.

---

## 1. Side by Side (`michidk/sidebyside`)

- **Upstream**: <https://github.com/michidk/sidebyside>
- **Live Demo**: <https://michidk.github.io/sidebyside/>
- **License**: Dual-licensed under **MIT OR Apache-2.0** (used here under the MIT License)
- **Copyright**: Copyright (c) 2026 Michael Lohr
- **Usage in `moon-linux`**:
  - Browser launch definitions, tuning flags, console parsers, and remote-control (CDP / WebDriver BiDi) protocol logic in `docs/sidebyside/`
  - Lazy `/nix/store` 9P filesystem (`store.mjs`), NAR/listing parser (`nar.mjs`), NAR fetcher (`fetch-nar.mjs`), and Wayland relay wiring (`gui.mjs`, `vm-main.mjs`)
  - Verified nixpkgs browser closure manifests in `docs/vendor/closures/*.json` (staged and SHA-256 verified at build time from `michidk/sidebyside@7a10909`)
  - Adapted to run **Wasm-less** via `f4ah6o/wasm2moon` (Async Split-ESM Linux 7.x kernel + Sync Split-ESM `wland` compositor + pure-JS `fzstd` Zstandard decompression)

```text
MIT License

Copyright (c) 2026 Michael Lohr

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 2. trynix (`fzakaria/trynix`)

- **Upstream**: <https://github.com/fzakaria/trynix>
- **License**: **MIT**
- **Copyright**: Copyright (c) 2026 Farid Zakaria
- **Usage in `moon-linux`**:
  - `docs/sidebyside/gui.mjs` follows `trynix`'s `site/js/gui.js` for the `kwshm` buffer source and `wlandr` relay flags (as also noted in `michidk/sidebyside/src/vm/gui.ts`).

```text
MIT License

Copyright (c) 2026 Farid Zakaria

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 3. wland (`pithings/wland`)

- **Upstream**: <https://github.com/pithings/wland>
- **npm Package**: `wland@0.1.0-261125-0023837` (pinned in `scripts/alpine/package.json`)
- **License**: **MPL-2.0 AND MIT**
  - Zig sources (`core/`, `server/`, `build.zig`) and binaries built from them (`wland.wasm`, `wlandr`) are licensed under the **Mozilla Public License 2.0 (MPL-2.0)**.
  - JavaScript/TypeScript client modules (`dist/*.mjs`) are licensed under the **MIT License**.
  - Protocol XML definitions retain their respective upstream licenses.
- **Copyright**: Copyright (c) 2026 Pooya Parsa `<pooya@pi0.io>`
- **Usage & MPL-2.0 Source Availability Notice**:
  - `wland` is installed via npm at GitHub Pages build time (`scripts/alpine/stage-pages.mjs`).
  - `wland.wasm` is transpiled at build time via `f4ah6o/wasm2moon` into Pure MoonBit → Sync Split-ESM JavaScript (`docs/vendor/wasm2moon-wland/`) so the browser executes the compositor without loading `wland.wasm`.
  - The guest ARM64 Wayland relay (`wlandr`) and unmodified JS client modules (`docs/vendor/wland/`) are staged alongside the full upstream `LICENSE` file (`docs/vendor/wland/LICENSE`).
  - In accordance with MPL-2.0 Section 3.2(a), the complete Source Code Form of `wland` is publicly available at <https://github.com/pithings/wland> (and the exact pinned package `wland@0.1.0-261125-0023837` on npm).

---

## 4. fzstd (`101arrowz/fzstd`)

- **Upstream**: <https://github.com/101arrowz/fzstd>
- **npm Package**: `fzstd@0.1.1` (pinned in `scripts/alpine/package.json`)
- **License**: **MIT**
- **Copyright**: Copyright (c) 2020 Arjun Barrett
- **Usage in `moon-linux`**:
  - Pure JavaScript Zstandard decompressor staged into `docs/vendor/fzstd/` at build time for Wasm-less NAR decompression in `docs/sidebyside/unzstd.worker.mjs` (replacing WebAssembly `zstddec`). Full license copied to `docs/vendor/fzstd/LICENSE`.

```text
MIT License

Copyright (c) 2020 Arjun Barrett

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 5. unkernel (`pithings/unkernel`)

- **Upstream**: <https://github.com/pithings/unkernel>
- **npm Package**: `unkernel@0.3.0-261208-e33fa0c` (pinned in `scripts/alpine/package.json`)
- **License**: **MIT AND GPL-2.0-only**
  - Linux kernel (`unkernel.wasm`, `unkernel-smp.wasm`) is licensed under **GPL-2.0-only**.
  - Host JavaScript SDK (`dist/web.mjs`, drivers) is licensed under **MIT**.
- **Usage in `moon-linux`**:
  - Installed via npm at build time (`scripts/alpine/stage-pages.mjs`).
  - `unkernel.wasm` (as well as optional `unkernel-smp.wasm`, `virgl.wasm`, and `kwvk-naga.wasm`) are transpiled at build time via `f4ah6o/wasm2moon` into Pure MoonBit → Split-ESM JavaScript (`docs/vendor/wasm2moon-kernel/`, `docs/vendor/wasm2moon-kernel-smp/`, `docs/vendor/wasm2moon-virgl/`, `docs/vendor/wasm2moon-kwvk-naga/`), and `.wasm` binaries are filtered out before staging so no `unkernel` `.wasm` binaries are shipped to GitHub Pages.
  - Upstream `LICENSE`, `LICENSE-MIT`, and `THIRD-PARTY.md` are staged in `docs/vendor/unkernel/`.

---

## 6. Related First-Party & Build-Time Dependencies

- **`f4ah6o/wasm2moon`** (<https://github.com/f4ah6o/wasm2moon>) — Apache-2.0 (`deps/wasm2moon/LICENSE`).
- **`f4ah6o/duckdb.mbt`** (<https://github.com/f4ah6o/duckdb.mbt>) — Apache-2.0 (staged license at `docs/vendor/duckdb.mbt/LICENSE`).

---

## 7. Runtime-Fetched Browser Packages (`cache.nixos.org`)

The Side by Side demo does **not** redistribute Firefox, Chromium, Epiphany, NetSurf, DejaVu Fonts, or CA certificate binaries in this repository. When a user launches a browser pane, the user's browser fetches signed nixpkgs NAR archives directly from `https://cache.nixos.org/` and verifies their SHA-256 hashes against `docs/vendor/closures/*.json` (staged and SHA-256 verified at build time from `michidk/sidebyside@7a10909`). Each upstream package remains subject to its respective open-source license (e.g., Firefox: MPL-2.0; Chromium: BSD-3-Clause; Epiphany / WebKitGTK: GPL / LGPL; NetSurf: GPL-2.0; DejaVu Fonts: Bitstream Vera / Arev permissive license).

---

## 8. mbtkernel (`bobzhang/mbtkernel`)

- **Upstream**: <https://github.com/bobzhang/mbtkernel>
- **Live Demo**: <https://bobzhang.github.io/mbtkernel/>
- **Usage in `moon-linux`**:
  - `docs/mbtkernel.html` and `docs/mbtkernel/` adapt the `mbtkernel` zero-distro Linux + Rust `moon` CLI workflow (including the `moonc.wasm` host bridge and `tar -xf - -C /` write-back protocol) to run on `moon-linux`'s Wasm-less `wasm2moon` Split-ESM Linux kernel (Mode B: kernel unwasm + host `moonc.wasm`; Mode C: 100% Wasm-less guest aarch64 `moonc` + pure-JS host `node` runner for `--target js`).
  - `moon-linux` does **not** redistribute `mbtkernel`'s binary assets (`runtime-base.tar.gz`, `core-bundle.tar.gz`, `moonc.wasm`, `moonc-aarch64.gz`); when a user launches the demo, the browser fetches those assets directly on demand from `https://bobzhang.github.io/mbtkernel/assets/`.
