// Run after npm ci in scripts/alpine and building the Pages JS bundles.
import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";
import { bootRealLinux, createLinuxVm, isLinuxBooted, writeDropFile, writeLinux } from "../../docs/unkernel-bridge.mjs";
import { loadMoonHandlers } from "../../docs/demos-common.mjs";
import { runExplorerPreset } from "../../docs/explorer-preset.mjs";
import { binTop, processes } from "../../docs/explorer-queries.mjs";

function useNodeAdapter(t) {
  // Only swap the platform adapter to the staged (wasm2moon-bound) Node entry:
  // the kernel, 9P filesystem, vsock command protocol and MoonBit engine all run
  // without a browser, guest network, or native WebAssembly API.
  const web = new URL("../../docs/vendor/unkernel/dist/web.mjs", import.meta.url).href;
  const node = new URL("../../docs/vendor/unkernel/dist/node.mjs", import.meta.url).href;
  const hooks = registerHooks({ resolve(specifier, context, next) {
    return specifier === web
      ? { url: node, shortCircuit: true }
      : next(specifier, context);
  } });
  t.after(() => hooks.deregister());
}

test("two independent VMs isolate extra commands and stop independently", async (t) => {
  useNodeAdapter(t);
  const boot = async (name) => {
    const guest = await createLinuxVm({ name, extraCommands: { "vm-name": () => name } });
    t.after(() => guest.stop());
    return guest;
  };
  const [server, client] = await Promise.all([boot("server"), boot("client")]);
  assert.equal(isLinuxBooted(), false);
  assert.equal((await server.vm.exec("vm-name")).stdout, "server");
  await server.stop();
  assert.equal(server.write("echo stopped"), false);
  assert.equal((await client.vm.exec("vm-name")).stdout, "client");
});

test("real guest reads initial and live drop files and propagates moon-sql exit status", async (t) => {
  useNodeAdapter(t);
  const results = [];
  const interactive = Promise.withResolvers();
  const dropRead = Promise.withResolvers();
  let terminal = "";
  const boot = bootRealLinux({ memoryMiB: 128, moonHandlers: await loadMoonHandlers(),
    enableDropMount: true, initialDropFiles: { "sales.csv": "qty\n12\n" },
    onOutput: (s) => {
      terminal += s;
      if (/qty\r?\n12\r?\n7\r?\n/.test(terminal)) dropRead.resolve();
    },
    onSqlResult: (r) => { results.push(r); interactive.resolve(r); },
  });
  await assert.rejects(bootRealLinux({}), /already in progress/);
  assert.equal(writeDropFile("early.txt", "x"), false);
  const vm = await boot;
  t.after(async () => {
    vm.stop();
    await vm.exited;
    assert.equal(isLinuxBooted(), false);
    assert.equal(writeDropFile("late.txt", "x"), false);
  });
  assert.ok(isLinuxBooted());
  // Keep coverage of the interactive shell used by the terminal demos.
  assert.ok(writeLinux('ls -la /bin | awk "NR>1 {print \\$5 \\"\\t\\" \\$9}" | moon-sql --tsv -c bytes,name "SELECT name, bytes FROM stdin ORDER BY bytes DESC LIMIT 10"'));
  const timer = setTimeout(() => interactive.reject(new Error(terminal.slice(-2000))), 45000);
  const preset = await interactive.promise.finally(() => clearTimeout(timer));
  assert.equal(preset.result.ok, true);
  assert.ok(preset.inputRows >= 10);
  assert.equal(preset.result.rows.length, 10);
  const { result: listing } = await runExplorerPreset(vm, binTop);
  assert.deepEqual(listing.columns, ['name', 'kind', 'bytes']);
  assert.equal(listing.rows.length, 10);
  assert.deepEqual(listing.rows[0].slice(0, 2), ['busybox', 'regular file']);
  assert.ok(Number(listing.rows[0][2]) > 7);
  const links = listing.rows.slice(1);
  assert.ok(links.every(([name, kind, size]) => !['.', '..'].includes(name) && kind === 'symbolic link' && Number(size) === 7));
  assert.deepEqual(links.map(([name]) => name), links.map(([name]) => name).sort());
  const { result: ps } = await runExplorerPreset(vm, processes);
  assert.equal(Number(ps.rows[0][0]), 1);
  assert.match(ps.rows[0][2], /^[A-Z]/);
  assert.match(ps.rows[0][3], /busybox init/);
  await assert.rejects(runExplorerPreset(vm, 'missing-moon-sql'), /not found.*exit 127/s);
  assert.ok(writeDropFile("more.csv", "7\n"));
  assert.ok(writeLinux("cat /mnt/drop/sales.csv /mnt/drop/more.csv"));
  const readTimer = setTimeout(() => dropRead.reject(new Error(terminal.slice(-2000))), 45000);
  await dropRead.promise.finally(() => clearTimeout(readTimer));
  const query = await vm.exec("/bin/sh", ["-c",
    `cat /mnt/drop/sales.csv /mnt/drop/more.csv | moon-sql --csv --header --json 'SELECT SUM(qty) AS total FROM stdin'`]);
  assert.equal(query.exitCode, 0, query.stderr);
  const json = JSON.parse(query.stdout);
  assert.equal(String(json.rows[0][0]), "19");
  assert.equal(results.at(-1).inputRows, 2);
  assert.deepEqual(results.at(-1).result, json);
  const bad = await vm.exec("/bin/sh", ["-c", `moon-sql 'SELECT * FROM missing' </dev/null`]);
  assert.notEqual(bad.exitCode, 0);
  assert.ok(bad.stderr.trim());
  assert.equal(results.at(-1).result.ok, false);
  const invalidBench = await vm.exec("moon-sql-bench", ["topn", "100.5"]);
  assert.notEqual(invalidBench.exitCode, 0);
  assert.match(invalidBench.stderr, /Usage: moon-sql-bench/);
});
