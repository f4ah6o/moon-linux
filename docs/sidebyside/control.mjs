// Browser remote control over CDP (Chromium) and WebDriver BiDi (Firefox / Firefox ESR).
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).
import { REMOTE_PORT } from "./browsers.mjs";
import { openWebSocket } from "./ws.mjs";

const within = (ms, what, p) =>
  Promise.race([
    p,
    new Promise((_, reject) => setTimeout(() => reject(new Error(`${what} timed out`)), ms)),
  ]);

async function rpc(vm, path) {
  const pending = new Map();
  let next = 1;
  const sock = await vm.connect(REMOTE_PORT, { timeout: 10_000 });
  const ws = await within(
    30_000,
    "the WebSocket handshake",
    openWebSocket(sock, `127.0.0.1:${REMOTE_PORT}`, path, (text) => {
      const m = JSON.parse(text);
      const call = m.id === undefined ? undefined : pending.get(m.id);
      if (!call) return;
      pending.delete(m.id);
      if (m.error) call.reject(new Error(m.message ?? JSON.stringify(m.error)));
      else call.resolve(m.result ?? {});
    }),
  );
  ws.closed.finally(() => {
    for (const call of pending.values()) call.reject(new Error("the remote-control connection closed"));
    pending.clear();
  });
  const call = (method, params = {}, ms = 60_000) =>
    within(
      ms,
      method,
      new Promise((resolve, reject) => {
        const id = next++;
        pending.set(id, { resolve, reject });
        ws.send(JSON.stringify({ id, method, params })).catch(reject);
      }),
    );
  return { call, close: () => void sock.close().catch(() => {}) };
}

async function attempt(vm, path, setup) {
  const conn = await rpc(vm, path);
  try {
    return await setup(conn.call);
  } catch (err) {
    conn.close();
    throw err;
  }
}

async function cdp(vm, mobileUA) {
  const targets = await (await vm.fetch(`http://127.0.0.1:${REMOTE_PORT}/json/list`)).json();
  const page = targets.find((t) => t.type === "page");
  if (!page) throw new Error("Chromium has no tab to control");
  return attempt(vm, new URL(page.webSocketDebuggerUrl).pathname, async (call) => {
    const own = String((await call("Browser.getVersion")).userAgent);
    return {
      navigate: async (url) => {
        await call("Page.navigate", { url });
      },
      async setMobile(on, reload) {
        await call("Emulation.setUserAgentOverride", { userAgent: on ? mobileUA : own });
        if (reload) await call("Page.reload");
      },
    };
  });
}

async function bidi(vm, mobileUA) {
  return attempt(vm, "/session", async (call) => {
    await call("session.new", { capabilities: {} }, 600_000);
    const tree = await call("browsingContext.getTree", { maxDepth: 0 });
    const context = tree.contexts?.[0]?.context;
    if (!context) throw new Error("Firefox has no tab to control");
    return {
      navigate: async (url) => {
        await call("browsingContext.navigate", { context, url, wait: "none" });
      },
      async setMobile(on, reload) {
        await call("emulation.setUserAgentOverride", { userAgent: on ? mobileUA : null });
        if (reload) await call("browsingContext.reload", { context, wait: "none" });
      },
    };
  });
}

export async function connectControl(vm, browser, timeout, log) {
  const remote = browser.remote;
  if (!remote) throw new Error(`${browser.label} has no remote control`);
  const until = Date.now() + timeout;
  for (;;) {
    try {
      return await (remote.protocol === "cdp" ? cdp : bidi)(vm, remote.mobileUA);
    } catch (err) {
      if (Date.now() > until) throw err;
      const why = String(err?.message ?? err);
      if (!why.includes("ECONNREFUSED")) log(`Remote control not ready: ${why}`);
      await new Promise((r) => setTimeout(r, 2000));
    }
  }
}
