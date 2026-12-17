/**
 * Pure-JS state & HTML rendering helpers for the Mode B vs Mode C live
 * comparison panel in mbtkernel.html. Zero WebAssembly API usage.
 */

export const COMPARE_TASKS = [
  { label: "moon build --target js (cold)", cmd: "moon build --target js", clear: true },
  { label: "moon run cmd/main --target js", cmd: "moon run cmd/main --target js", clear: false },
  { label: "moon test --target js (cold)", cmd: "moon test --target js", clear: true },
];

export function escapeHtml(str) {
  return String(str)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

export function createCompareRows(tasks = COMPARE_TASKS) {
  return tasks.map((task) => ({
    ...task,
    b: { status: "pending", wallMs: null, exitCode: null, startedAt: null },
    c: { status: "pending", wallMs: null, exitCode: null, startedAt: null },
  }));
}

export function formatDurationMs(ms) {
  const rounded = Math.max(0, Math.round(ms));
  if (rounded >= 10000) {
    return `${rounded.toLocaleString("en-US")} ms (${(rounded / 1000).toFixed(1)}s)`;
  }
  return `${rounded.toLocaleString("en-US")} ms`;
}

export function formatCellHtml(cell, nowMs) {
  if (cell.status === "running") {
    const elapsedSec = Math.max(0, (nowMs - (cell.startedAt ?? nowMs)) / 1000).toFixed(1);
    return `<span class="cmp-live"><span class="cmp-spinner" aria-hidden="true"></span>実行中 ${elapsedSec} s</span>`;
  }
  if (cell.status === "done") {
    const exitNote =
      cell.exitCode !== 0 && cell.exitCode !== null
        ? ` <span class="cmp-err">(exit ${escapeHtml(cell.exitCode)})</span>`
        : "";
    return `<span class="cmp-done">${formatDurationMs(cell.wallMs)}</span>${exitNote}`;
  }
  if (cell.status === "cancelled") {
    return `<span class="cmp-muted">中止</span>`;
  }
  if (cell.status === "error") {
    return `<span class="cmp-err">エラー</span>`;
  }
  return `<span class="cmp-muted">待機中</span>`;
}

export function formatRatioHtml(row) {
  if (row.b.status === "done" && row.c.status === "done") {
    const ratio = (row.c.wallMs / Math.max(1, row.b.wallMs)).toFixed(2);
    return `<span class="cmp-ratio">${ratio}×</span>`;
  }
  if (row.b.status === "running" || row.c.status === "running") {
    return `<span class="cmp-muted">計測中...</span>`;
  }
  return `<span class="cmp-muted">—</span>`;
}

export function computeCompareProgress(rows, prepDone = true) {
  const total = rows.length * 2;
  if (total === 0) return { completed: 0, total: 0, pct: 100 };
  let completed = 0;
  let running = 0;
  for (const row of rows) {
    if (row.b.status === "done") completed += 1;
    else if (row.b.status === "running") running += 1;
    if (row.c.status === "done") completed += 1;
    else if (row.c.status === "running") running += 1;
  }
  if (!prepDone) {
    return { completed, total, pct: 5 };
  }
  if (completed >= total) {
    return { completed: total, total, pct: 100 };
  }
  const pct = Math.min(99, Math.max(8, Math.round(((completed + running * 0.35) / total) * 100)));
  return { completed, total, pct };
}

export function renderCompareTableRowsHtml(rows, nowMs = Date.now()) {
  return rows
    .map((row) => {
      const isRunning = row.b.status === "running" || row.c.status === "running";
      const isDone = row.b.status === "done" && row.c.status === "done";
      const rowClass = isRunning ? "running-row" : isDone ? "done-row" : "";
      return `<tr${rowClass ? ` class="${rowClass}"` : ""}>
        <td><code>${escapeHtml(row.label)}</code></td>
        <td class="num">${formatCellHtml(row.b, nowMs)}</td>
        <td class="num">${formatCellHtml(row.c, nowMs)}</td>
        <td class="num">${formatRatioHtml(row)}</td>
      </tr>`;
    })
    .join("");
}
