import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { executeMoonSql, parseMoonSqlArgs, parseTabularInput, runSqlBenchmark } from "../../docs/moon-sql-runtime.mjs";

test("parseMoonSqlArgs parses flags and SQL query", () => {
  const opts = parseMoonSqlArgs([
    "--tsv",
    "--header",
    "-c",
    "crc,path",
    "--raw",
    "SELECT crc, COUNT(*) FROM stdin GROUP BY crc",
  ]);
  assert.equal(opts.mode, "tsv");
  assert.equal(opts.header, true);
  assert.deepEqual(opts.cols, ["crc", "path"]);
  assert.equal(opts.format, "tsv");
  assert.equal(opts.sql, "SELECT crc, COUNT(*) FROM stdin GROUP BY crc");
});

test("parseTabularInput infers BIGINT and VARCHAR columns from colon-delimited /etc/passwd", () => {
  const passwd = [
    "root:x:0:0:root:/root:/bin/sh",
    "nobody:x:65534:65534:nobody:/:/sbin/nologin",
  ].join("\n");
  const parsed = parseTabularInput(passwd, {
    mode: "colon",
    header: false,
    cols: ["user", "pw", "uid", "gid", "gecos", "home", "shell"],
  });
  assert.deepEqual(parsed.headers, ["user", "pw", "uid", "gid", "gecos", "home", "shell"]);
  assert.deepEqual(parsed.types, [
    "VARCHAR",
    "VARCHAR",
    "BIGINT",
    "BIGINT",
    "VARCHAR",
    "VARCHAR",
    "VARCHAR",
  ]);
  assert.equal(parsed.rowCount, 2);
});

test("parseTabularInput handles quoted CSV with header", () => {
  const csv = 'item,qty,note\n"apple, red",12,"ok"\nbanana,5,"fresh"\n';
  const parsed = parseTabularInput(csv, {
    mode: "csv",
    header: true,
    cols: null,
  });
  assert.deepEqual(parsed.headers, ["item", "qty", "note"]);
  assert.deepEqual(parsed.types, ["VARCHAR", "BIGINT", "VARCHAR"]);
  assert.equal(parsed.rowCount, 2);
  assert.equal(parsed.rowsTsv.split("\n")[0], "apple, red\t12\tok");
});

test("parseTabularInput preserves trailing command text in whitespace mode", () => {
  const ps = "  1 root /sbin/init --quiet\n 42 root sh -c echo hi\n";
  const parsed = parseTabularInput(ps, {
    mode: "ws",
    header: false,
    cols: ["pid", "user", "cmd"],
  });
  assert.deepEqual(parsed.types, ["BIGINT", "VARCHAR", "VARCHAR"]);
  assert.equal(parsed.rowsTsv.split("\n")[0], "1\troot\t/sbin/init --quiet");
});

// Run after `node scripts/build-moon-sql.mjs`, using the actual Pages assets.
test("SQL queries aggregate stdin and return matching text and structured results", async () => {
  const result = await executeMoonSql(["--csv", "--header", "--raw", "SELECT SUM(qty) FROM stdin"], "qty\n12\n5\n");
  assert.equal(result.text, "17");
  assert.deepEqual(result.json.rows, [["17"]]);
  assert.equal(result.inputRows, 2);
  assert.equal((await executeMoonSql(["--raw", "SELECT 42"], "")).text, "42");
  assert.equal((await executeMoonSql(["--lines", "--raw", "SELECT COUNT(*) FROM stdin"], "")).text, "0");
});

test("compiled JS and Wasm execute all three SQL workloads", async t => {
  const wasmUrl = new URL("../../docs/moon-sql.wasm", import.meta.url);
  const fetch = t.mock.method(globalThis, "fetch", async url => {
    assert.equal(url.href, wasmUrl.href);
    return new Response(await readFile(url));
  });
  for (const [kindId, expected] of [10, 8, 8].entries()) {
    const result = await runSqlBenchmark({ kindId, nRows: 256 });
    assert.equal(result.jsResult.row_count, expected);
    assert.equal(result.wasmRows, expected);
    assert.equal(result.wasmCached, kindId !== 0);
  }
  assert.equal(fetch.mock.callCount(), 1);
});
