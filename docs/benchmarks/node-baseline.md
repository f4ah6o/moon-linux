# `moon-node` 実測ベースライン：実 Node.js (Alpine aarch64) × Zygote スナップショット × AF_VSOCK ハイブリッド

`f4ah6o/moon-linux`（`unkernel@0.3.0-261208-e33fa0c`、Linux `7.3.8+ aarch64`、Alpine `3.24.4` EROFS、ゲストメモリ 1024 MiB）上で、公式 `linux-arm64-musl` 版 **Node.js `v24.24.0`** を実測し、3 層ハイブリッド構成（実 Node.js ＋ Zygote スナップショット ＋ `AF_VSOCK` ホスト JS / Wasm オフロード）の効果を検証した記録。

- **計測環境**: Linux x86_64 (2 vCPU, 7.8 GiB RAM)、ホスト Node.js `v24.24.0` (JSPI 有効)
- **ゲスト Node.js**: `node-v24.24.0-linux-arm64-musl`（未 strip 124 MiB ELF、追加共有ライブラリは Alpine 3.24 の `libgcc_s.so.1` 130 KiB のみ）

## 1. 起動・スナップショット復元ベースライン

| 経路 | 実行内容 | wall (ms) | inner (ms) | 備考 |
|---|---|---:|---:|---|
| VM 起動 (`createKernel`) | Alpine 起動まで | 124.5 | — | — |
| 実 `node` (JIT) 初回コールド | `console.log('ok')` | 3,254.1 | — | 124 MiB ELF ロード＋V8 初期化 |
| 実 `node` (JIT) ウォーム | `console.log('ok')` | 2,157.1 | — | ページキャッシュ済み（2〜3 回目） |
| 実 `node --jitless` ウォーム | `console.log('ok')` | 2,066.0 | — | JIT 有効との差は約 90 ms |
| **実 `node` Zygote 常駐（復元後）** | `1 + 1` (`vm.runInNewContext`) | **59.1** | **21.4** | コールド比 **約 55x** / ウォーム比 **約 36x** 高速 |
| ホスト `AF_VSOCK` (`moon-node-eval`) | `console.log('ok')` | **9.6** | — | Zygote 比さらに約 6x 高速 |

- **Zygote VM スナップショット**: 作成 `285.9 ms` / 復元 `407.8 ms` / サイズ 生 `218.45 MiB`（gzip `55.56 MiB`）。
  未 strip の 124 MiB `node` を tmpfs（RAM）へ置いた状態の実測であり、strip＋EROFS 配置によりスナップショット差分をさらに削減可能。

## 2. ワークロード別実測（実 Node.js vs ホストオフロード）

カッコ内はプロセス起動込みの `wallMs`、先頭が処理本体の `innerMs`。

| ワークロード | ゲスト `node` (JIT) | ゲスト `node --jitless` | ホスト `AF_VSOCK` (Tier 1/2) | 処理本体の速度比 |
|---|---:|---:|---:|---:|
| 素数篩 50 万件 (Pure JS) | `554.3 ms` (`2,845 ms`) | `753.4 ms` (`2,688 ms`) | **`6.04 ms`** (`16.0 ms`) | **約 92x** |
| 素数篩 50 万件 (Zygote 復元後) | **`373.8 ms`** (`399.8 ms`) | — | **`6.04 ms`** (`16.0 ms`) | **約 62x** |
| JSON parse+stringify ×400 | `1,004.8 ms` (`3,067 ms`) | `880.3 ms` (`2,975 ms`) | **`29.52 ms`** (`37.4 ms`) | **約 34x** |
| Crypto SHA-256 (16 MiB) | `132.5 ms` (`2,517 ms`) | `126.2 ms` (`2,386 ms`) | **`12.25 ms`** (`29.6 ms`) | **約 11x** |
| Zlib `gzipSync` (4 MiB) | `175.6 ms` (`2,692 ms`) | `147.8 ms` (`3,134 ms`) | **`20.39 ms`** (`34.2 ms`) | **約 8.6x** |
| Wasm `sum(50M)` | `578.6 ms` (`2,711 ms`) | 不可 (`WebAssembly` 無効) | **`46.10 ms`** (`52.7 ms`) | **約 12.5x** |

## 3. 実測から確定した設計方針

1. **実 `node` はデフォルト JIT 有効で運用する**: `unkernel` (`kwemu`) 上でも V8 JIT は安定動作し、Pure JS ループは `--jitless` より 1.36x 高速。また `--jitless` は `WebAssembly` を無効化してしまう。
2. **起動遅延は Zygote ＋ VM スナップショットで解消する**: プロセス起動ごとの ~2.1–3.2 秒のコストが最大のボトルネックであり、Zygote 常駐スナップショット復元により 59 ms 台まで短縮できる。
3. **ホットパスは `AF_VSOCK` でホストへ逃がす**: `NODE_OPTIONS="--require /opt/moon-node/accel.cjs"` を介して、Pure JS の計算（`moon-node-eval`）、暗号・圧縮（`moon-node-crypto` / `moon-node-zlib`）、Wasm 実行（`moon-node-wasm`、SHA-256 キャッシュ付きで 2 回目以降 `16.9 ms`）をホストへ透過委譲する。

## 再現方法

```sh
./scripts/alpine/setup.sh
node scripts/alpine/node-probe.mjs
# Zygote スナップショットを生成して復元検証する場合:
node scripts/alpine/node-probe.mjs --snapshot dist/node-zygote.snap
```
