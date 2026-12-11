// Shared Pure MoonBit `duckdb.mbt/engine` runtime for `moon-linux` demos.
// Supports both JS target (`./moon-sql.mjs`) and Wasm target (`./moon-sql.wasm`).

let jsEnginePromise = null;
let wasmInstancePromise = null;

export async function loadMoonSqlJs() {
  if (!jsEnginePromise) {
    jsEnginePromise = import("./moon-sql.mjs");
  }
  return jsEnginePromise;
}

export async function loadMoonSqlWasm() {
  if (wasmInstancePromise) return { instance: await wasmInstancePromise, cached: true };
  const t0 = performance.now();
  const url = new URL("./moon-sql.wasm", import.meta.url);
  wasmInstancePromise = fetch(url)
      .then((res) => {
        if (!res.ok) throw new Error(`Failed to load moon-sql.wasm (HTTP ${res.status})`);
        return res.arrayBuffer();
      })
      .then((buf) => WebAssembly.instantiate(buf, {}))
      .then(({ instance }) => instance)
      .catch(err => { wasmInstancePromise = null; throw err; });
  const wasmInstance = await wasmInstancePromise;
  const compileMs = performance.now() - t0;
  return { instance: wasmInstance, cached: false, compileMs };
}

/**
 * Parse `moon-sql` CLI arguments from Linux guest.
 * Supported flags:
 *   --tsv | --csv | --colon | --ws | --lines
 *   --header | --no-header
 *   -c col1,col2,... | --cols col1,col2,...
 *   --table name (default: stdin)
 *   --raw | --tsv-out | --json
 */
export function parseMoonSqlArgs(args = []) {
  const opts = {
    mode: "ws",
    header: false,
    cols: null,
    table: "stdin",
    format: "table",
    sql: "",
  };
  const positional = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === "--tsv") opts.mode = "tsv";
    else if (a === "--csv") opts.mode = "csv";
    else if (a === "--colon") opts.mode = "colon";
    else if (a === "--ws") opts.mode = "ws";
    else if (a === "--lines") opts.mode = "lines";
    else if (a === "--header") opts.header = true;
    else if (a === "--no-header") opts.header = false;
    else if (a === "--raw" || a === "--tsv-out") opts.format = "tsv";
    else if (a === "--json") opts.format = "json";
    else if ((a === "-c" || a === "--cols") && i + 1 < args.length) {
      opts.cols = args[++i]
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
    } else if (a === "--table" && i + 1 < args.length) {
      opts.table = args[++i].replace(/[^A-Za-z0-9_]/g, "") || "stdin";
    } else {
      positional.push(a);
    }
  }
  opts.sql = positional.join(" ").trim();
  return opts;
}

function splitCsvLine(line) {
  const out = [];
  let cur = "";
  let inQuotes = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (inQuotes) {
      if (ch === '"' && line[i + 1] === '"') {
        cur += '"';
        i++;
      } else if (ch === '"') {
        inQuotes = false;
      } else {
        cur += ch;
      }
    } else if (ch === '"') {
      inQuotes = true;
    } else if (ch === ",") {
      out.push(cur);
      cur = "";
    } else {
      cur += ch;
    }
  }
  out.push(cur);
  return out;
}

function splitLine(line, mode, expectedCols) {
  if (mode === "lines") return [line];
  if (mode === "tsv") return line.split("\t");
  if (mode === "colon") return line.split(":");
  if (mode === "csv") return splitCsvLine(line);
  // Default: whitespace-separated; if expectedCols is known, keep the tail in the last column
  // (handy for `ps` command strings or filenames with spaces).
  const trimmed = line.trim();
  if (!trimmed) return [];
  const parts = trimmed.split(/\s+/);
  if (expectedCols && expectedCols > 1 && parts.length > expectedCols) {
    const head = parts.slice(0, expectedCols - 1);
    head.push(parts.slice(expectedCols - 1).join(" "));
    return head;
  }
  return parts;
}

function sanitizeColumnName(name, idx) {
  const cleaned = String(name || "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_]+/g, "_")
    .replace(/^_+|_+$/g, "");
  if (!cleaned || /^[0-9]/.test(cleaned)) return `c${idx + 1}`;
  return cleaned;
}

const INT_RE = /^[+-]?\d+$/;

/**
 * Convert raw stdin text into normalized TSV + inferred column headers/types
 * for `sql_query_tsv` (`append_chunk` fast path in `duckdb.mbt/engine`).
 */
export function parseTabularInput(text, opts) {
  const rawLines = text
    .replace(/\r\n/g, "\n")
    .split("\n")
    .filter((l) => l.trim().length > 0);
  if (rawLines.length === 0 && !opts.cols?.length && opts.mode !== "lines") {
    return { headers: [], types: [], rowsTsv: "", rowCount: 0 };
  }

  let startIdx = 0;
  let headers = opts.cols ? opts.cols.map((c, i) => sanitizeColumnName(c, i)) : null;

  if (opts.header && rawLines.length) {
    const hdrCells = splitLine(rawLines[0], opts.mode, headers ? headers.length : 0);
    if (!headers) {
      headers = hdrCells.map((c, i) => sanitizeColumnName(c, i));
    }
    startIdx = 1;
  }

  const parsedRows = [];
  let maxCols = headers ? headers.length : 0;
  for (let i = startIdx; i < rawLines.length; i++) {
    const cells = splitLine(rawLines[i], opts.mode, headers ? headers.length : 0);
    if (cells.length === 0) continue;
    if (cells.length > maxCols) maxCols = cells.length;
    parsedRows.push(cells);
  }

  if (!headers) {
    if (opts.mode === "lines") {
      headers = ["line"];
    } else {
      headers = Array.from({ length: maxCols }, (_, i) => `c${i + 1}`);
    }
  }
  const colCount = headers.length;

  // Infer BIGINT vs VARCHAR per column (only if every non-empty cell is an integer).
  const types = new Array(colCount).fill("VARCHAR");
  for (let c = 0; c < colCount; c++) {
    let sawNonEmpty = false;
    let allInt = true;
    for (let r = 0; r < parsedRows.length; r++) {
      const val = (parsedRows[r][c] ?? "").trim();
      if (!val) continue;
      sawNonEmpty = true;
      if (!INT_RE.test(val) || val.length > 18) {
        allInt = false;
        break;
      }
    }
    if (sawNonEmpty && allInt) types[c] = "BIGINT";
  }

  // Normalize rows to TSV (stripping embedded tabs/newlines so MoonBit split_by is exact).
  const tsvLines = parsedRows.map((row) => {
    const cells = new Array(colCount);
    for (let c = 0; c < colCount; c++) {
      cells[c] = String(row[c] ?? "").replace(/[\t\r\n]/g, " ");
    }
    return cells.join("\t");
  });

  return {
    headers,
    types,
    rowsTsv: tsvLines.join("\n"),
    rowCount: parsedRows.length,
  };
}

/**
 * Execute `moon-sql` using `duckdb.mbt/engine` (JS target).
 * Returns `{ text, json, ms, inputRows, opts }`.
 */
export async function executeMoonSql(args, stdinText) {
  const opts = parseMoonSqlArgs(args);
  if (!opts.sql) {
    return {
      text: "Usage: moon-sql [--tsv|--csv|--colon|--ws|--lines] [--header] [-c col1,col2] [--raw|--json] \"SELECT ...\"",
      json: null,
      ms: 0,
      inputRows: 0,
      opts,
    };
  }
  const engine = await loadMoonSqlJs();
  const parsed = parseTabularInput(stdinText || "", opts);
  const t0 = performance.now();

  const jsonStr = parsed.headers.length
    ? engine.sql_query_tsv(opts.table, parsed.headers.join("\t"), parsed.types.join("\t"), parsed.rowsTsv, "", opts.sql, "json")
    : engine.sql_exec_json("", opts.sql);
  const json = JSON.parse(jsonStr);
  const ms = performance.now() - t0;
  let textOut = jsonStr;
  if (opts.format !== "json") {
    if (!json.ok) textOut = `ERROR: ${json.error}`;
    else if (opts.format === "tsv") textOut = json.rows.map(row => row.join("\t")).join("\n");
    else if (!json.columns.length) textOut = "(0 rows)";
    else {
      const widths = json.columns.map(name => Math.min(48, name.length));
      for (const row of json.rows) row.forEach((v, i) => { widths[i] = Math.min(48, Math.max(widths[i], v.length)); });
      const line = cells => cells.map((v, i) => v.padEnd(widths[i])).join(" | ");
      textOut = [line(json.columns), widths.map(w => "-".repeat(w)).join("-+-"),
        ...json.rows.map(line), `(${json.row_count} rows)`].join("\n");
    }
  }

  return {
    text: textOut,
    json,
    ms,
    inputRows: parsed.rowCount,
    opts,
  };
}

export const BENCH_WORKLOADS = [
  {
    id: 0,
    key: "topn",
    label: "TopN (ORDER BY score DESC LIMIT 10)",
    sql: "SELECT id, grp, score FROM items ORDER BY score DESC LIMIT 10",
  },
  {
    id: 1,
    key: "hashjoin",
    label: "Hash Join + Group By (orders ⋈ users)",
    sql: "SELECT u.region, COUNT(*) AS cnt, SUM(o.amount) AS total FROM orders o JOIN users u ON o.uid = u.id GROUP BY u.region ORDER BY total DESC",
  },
  {
    id: 2,
    key: "groupby",
    label: "Group By Aggregation (COUNT / SUM / MAX)",
    sql: "SELECT grp, COUNT(*) AS cnt, SUM(score) AS total, MAX(score) AS peak FROM items GROUP BY grp ORDER BY total DESC LIMIT 8",
  },
];

/**
 * Run the exact same Pure MoonBit `duckdb.mbt/engine` benchmark on both
 * `--target js` and `--target wasm` (cached WebAssembly.Module).
 */
export async function runSqlBenchmark({ kindId = 0, nRows = 20000 } = {}) {
  const [jsEngine, wasm] = await Promise.all([loadMoonSqlJs(), loadMoonSqlWasm()]);

  const tj0 = performance.now();
  const jsRows = jsEngine.wasm_bench_run(kindId, nRows);
  const jsMs = performance.now() - tj0;

  const tw0 = performance.now();
  const wasmRows = wasm.instance.exports.wasm_bench_run(kindId, nRows);
  const wasmMs = performance.now() - tw0;

  const jsJson = JSON.parse(jsEngine.sql_bench_run(kindId, nRows));
  if (!jsJson.ok || jsRows !== wasmRows || jsRows !== jsJson.row_count) {
    throw new Error(jsJson.error || `Benchmark row counts disagree: JS=${jsRows}, Wasm=${wasmRows}, preview=${jsJson.row_count}`);
  }
  const workload = BENCH_WORKLOADS.find((w) => w.id === kindId) || BENCH_WORKLOADS[0];
  return {
    workload,
    nRows,
    jsMs,
    wasmMs,
    speedup: wasmMs > 0 ? jsMs / wasmMs : 1,
    jsResult: jsJson,
    wasmRows,
    wasmCached: wasm.cached,
  };
}
