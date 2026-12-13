// Shared UI helpers for moon-linux demo catalog pages.

export function initCapabilityBadges() {
  const hasJspi =
    typeof WebAssembly !== "undefined" && typeof WebAssembly.Suspending === "function" && typeof WebAssembly.promising === "function";
  const setBadge = (id, text, ok) => {
    const el = document.getElementById(id);
    if (!el) return;
    el.textContent = text;
    el.className = "badge " + (ok ? "ok" : "warn");
  };
  setBadge("b-jspi", hasJspi ? "JSPI: 対応 (不要)" : "JSPI: 不要 (wasm2moon)", true);
  setBadge("b-coi", "COI: " + (window.crossOriginIsolated ? "ON" : "OFF"), !!window.crossOriginIsolated);
  return { hasJspi, coi: !!window.crossOriginIsolated };
}

export function bindCoiButton(buttonId = "btn-coi") {
  const btn = document.getElementById(buttonId);
  if (!btn) return;
  if (window.crossOriginIsolated || !("serviceWorker" in navigator)) {
    btn.disabled = true;
    btn.textContent = window.crossOriginIsolated ? "COI 有効" : "COI 設定不可";
    return;
  }
  btn.addEventListener("click", async () => {
    if (!("serviceWorker" in navigator)) return;
    btn.disabled = true;
    btn.textContent = "COI 設定中...";
    try {
      await navigator.serviceWorker.register("./coi-serviceworker.js", { scope: "./" });
      await navigator.serviceWorker.ready;
      if (!navigator.serviceWorker.controller) {
        await new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error("COI setup timed out")), 5000);
          const done = () => {
            clearTimeout(timer);
            resolve();
          };
          navigator.serviceWorker.addEventListener("controllerchange", done, { once: true });
          if (navigator.serviceWorker.controller) done();
        });
      }
      location.reload();
    } catch (e) {
      btn.disabled = false;
      btn.textContent = "ブラウザ分離 (COI) を有効化";
      alert("COI の有効化に失敗しました: " + e.message);
    }
  });
}

export async function loadMoonHandlers() {
  const mod = await import("./demo.mjs");
  return {
    crc32Bytes: (u8) => mod.demo_crc32_bytes(u8),
    crc32Init: () => mod.demo_crc32_init(),
    crc32Update: (state, chunk) => mod.demo_crc32_update(state, chunk),
    crc32Finish: (state, total) => mod.demo_crc32_finish(state, total),
    rleBytes: (u8) => mod.demo_rle_bytes(u8),
    runWasmPod: () => mod.demo_run_wasm_pod(),
    transpileWasmPod: () => mod.demo_transpile_wasm_pod(),
  };
}

// The bridge owns one VM per page. Do not start a second boot or clear
// the active console while the first request is still loading assets.
export function bindBoot(id, start) {
  const btn = document.getElementById(id);
  btn.addEventListener("click", async () => {
    const buttons = document.querySelectorAll('button[id^="btn-boot"]');
    buttons.forEach((b) => { b.disabled = true; });
    try { await start(); }
    finally { buttons.forEach((b) => { b.disabled = false; }); }
  });
}

export function addTraceItem(traceListEl, { layer, title, detail }) {
  if (!traceListEl) return;
  const item = document.createElement("div");
  item.className = "trace-item " + (layer || "");
  const time = new Date().toLocaleTimeString();
  const heading = document.createElement("div");
  heading.className = "trace-title";
  heading.textContent = `[${time}] ${title}`;
  const description = document.createElement("div");
  description.className = "trace-detail";
  description.textContent = detail;
  item.append(heading, description);
  traceListEl.prepend(item);
}

export function renderSqlTable(containerEl, metaEl, payload) {
  if (!containerEl) return;
  const res = payload?.result;
  if (!res) {
    containerEl.innerHTML = `<div style="padding:1rem;color:var(--muted);font-size:.82rem;">SQL 実行待ち...</div>`;
    return;
  }
  if (!res.ok) {
    if (metaEl) metaEl.textContent = `ERROR (${(payload.ms || 0).toFixed(2)} ms)`;
    containerEl.innerHTML = `<div style="padding:.85rem;color:var(--red);font-family:var(--mono);font-size:.8rem;">ERROR: ${escapeHtml(res.error || "Unknown error")}</div>`;
    return;
  }
  if (metaEl) {
    metaEl.textContent =
      `in=${payload.inputRows ?? 0} rows → out=${res.row_count} rows | duckdb.mbt ${payload.ms.toFixed(2)} ms` +
      (payload.totalMs != null ? ` (ホスト処理全体 ${payload.totalMs.toFixed(2)} ms)` : "");
  }
  if (!res.columns || res.columns.length === 0) {
    containerEl.innerHTML = `<div style="padding:.85rem;color:var(--muted);font-family:var(--mono);font-size:.8rem;">(0 rows)</div>`;
    return;
  }
  const head = res.columns.map((c) => `<th>${escapeHtml(c)}</th>`).join("");
  const body = (res.rows || [])
    .map(
      (row) =>
        `<tr>${row.map((cell) => `<td>${escapeHtml(cell)}</td>`).join("")}</tr>`
    )
    .join("");
  containerEl.innerHTML = `<table class="sql-table"><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table>`;
}

export function escapeHtml(str) {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}
