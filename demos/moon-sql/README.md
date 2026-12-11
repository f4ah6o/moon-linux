# デモカタログのローカルビルド

公開版は [GitHub Pages](https://f4ah6o.github.io/moon-linux/) にある。Linux コンソールではゲストの `moon-sql` が AF_VSOCK を介してブラウザ側の SQL 実装を呼ぶ。JS と Wasm の比較ページはゲストを起動せず、同じ MoonBit ソースから作った二つの成果物を使う。

Node.js 24 以降（JSPI 対応）、npm、MoonBit を用意し、moon-linux のルートで実行する。SQL 部分の依存は隣に置いた `duckdb.mbt`。既存の作業ブランチを切り替えないよう、専用のチェックアウトを使う。

```sh
(cd .. && gh git clone f4ah6o/duckdb.mbt duckdb-pages)
git -C ../duckdb-pages checkout --detach 0067af599ab7464c83cad5164e655a857192ca89
moon update
moon test --target js
moon build --target js --release
cp _build/js/release/build/demo/demo.js docs/demo.mjs
DUCKDB_MBT_DIR="$PWD/../duckdb-pages" node scripts/build-moon-sql.mjs
npm ci --prefix scripts/alpine --ignore-scripts --no-audit --no-fund
node scripts/alpine/stage-pages.mjs
node --test scripts/alpine/*.test.mjs
```

生成した JS、Wasm、SDK、Alpine イメージはコミットしない。`main` の push で GitHub Actions がビルドとテストをやり直し、`docs` を Pages にデプロイする。
