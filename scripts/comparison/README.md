# 同一 Alpine イメージでの3経路比較

`unkernel` の Node SDK 直接実行、MoonBit `PortableEngine` から同期ブリッジ経由で同 SDK を呼ぶ経路、`go-linux` の Go API 直接実行を比較する。MoonBit が単独で AArch64 の命令を実行する比較ではない。

## 準備

Linux 上で **moon-linux リポジトリのルート**から実行する。初回は依存とイメージを取得するネットワーク接続、MoonBit (`moon`)、JSPI 対応 Node.js 24 以降、npm、Go、Git、`gh git clone`、Python 3、util-linux (`taskset`, `flock`) が必要。再現時のツールの目安は Node.js 26.15.0、moon 0.1.20261126、Go 1.26.5。Go のソースは隣のディレクトリに置き、このリポジトリには追加しない。

```sh
unset UNKERNEL_CACHE_DIR
sh scripts/alpine/setup.sh
moon build --target js --target-dir _build/comparison scripts/comparison/portable
# ../go-linux がまだ存在しない場合のみ
(cd .. && gh git clone goccy/go-linux)
# 専用のクリーンな checkout で実行
git -C ../go-linux checkout --detach 4031a4e99e4cd312a6a2011613d87dff256ad631
repo=$PWD
(cd ../go-linux && CGO_ENABLED=0 GOTOOLCHAIN=local go build \
    -o "$repo/_build/comparison/run-go" "$repo/scripts/comparison/main.go")
```

`setup.sh` は npm のロックファイルを使用する。3経路とも `scripts/alpine/.cache/v0.3.0-261208-e33fa0c/alpine.erofs` を使用する。測定前に Python が SHA-256 `dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a` を検査する。JS 経路では既存の Alpine ヘルパーも VM 初期化時にイメージを検証する。Go 側は同じファイルを直接開く（VM メモリ上限 2 GiB）。

## 検査と計測

```sh
python3 scripts/comparison/run.py check
taskset -pc $$                       # 使用可能な CPU を確認
CPUS=0-3                             # 必要なら使用可能な4 CPUに変更
for mode in startup hash; do
  flock _build/comparison/bench.lock taskset -c "$CPUS" \
    python3 scripts/comparison/run.py "$mode" > "_build/comparison/$mode.json" || break
done
```

- `check` は3経路でバイナリ標準入出力、一時ファイルの作成・読取り・削除、標準エラーと終了コード23を検査する。1つでも失敗すると非ゼロ終了する。
- `startup` は新規ホストプロセスの生成直前から `/bin/sh -c 'printf ok'` が正常終了しプロセスを回収するまでの壁時計時間。OS のページキャッシュは消去しない。イメージ変換やダウンロードは対象外。SDK と Go の初期化手順は同一ではなく、MoonBit の起動時間には子プロセスでのシェル取得と実行も含む。
- `hash` は新規 VM 内に 1 MiB のゼロファイルを用意した後、1回のシェル exec で `sha256sum` を32回実行する。**内側の exec 前後のみ**をホストの単調時計で計測し、VM 起動・ファイル準備・結果検証は除く。全32行と終了コードを検査する。MoonBit の値はブリッジ先の SDK 時間であり、MoonBit 側の往復時間ではない。
- 各モードは3経路を1回ずつ予熱後、実行順を毎ラウンド交替して各10回測る。JSON の `ms` は個別値、`median/min/max` は同じ単位の要約。動作確認だけなら `--samples 1` を付ける（予熱は残る）。CPU 割当は子プロセスに継承されるため、別環境の結果には割当やバージョンを併記する。
