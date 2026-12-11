// Run after npm ci in scripts/alpine and building the Pages JS bundles.
import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";
import { bootRealLinux, isLinuxBooted, writeDropFile } from "../../docs/unkernel-bridge.mjs";
import { loadMoonHandlers } from "../../docs/demos-common.mjs";

test("real guest reads initial and live drop files and propagates moon-sql exit status", async (t) => {
  // Only swap the platform adapter: the kernel, 9P filesystem, vsock command
  // protocol and MoonBit engine all run, without a browser or guest network.
  const web = new URL("../../docs/vendor/unkernel/dist/web.mjs", import.meta.url).href;
  const hooks = registerHooks({ resolve(specifier, context, next) {
    return specifier === web
      ? { url: import.meta.resolve("unkernel/node"), shortCircuit: true }
      : next(specifier, context);
  } });
  t.after(() => hooks.deregister());
  const results = [];
  const boot = bootRealLinux({ memoryMiB: 128, moonHandlers: await loadMoonHandlers(),
    enableDropMount: true, initialDropFiles: { "sales.csv": "qty\n12\n" },
    onSqlResult: (r) => results.push(r),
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
  assert.ok(writeDropFile("more.csv", "7\n"));
  const query = await vm.exec("/bin/sh", ["-c",
    `cat /mnt/drop/sales.csv /mnt/drop/more.csv | moon-sql --csv --header --json 'SELECT SUM(qty) AS total FROM stdin'`]);
  assert.equal(query.exitCode, 0, query.stderr);
  const json = JSON.parse(query.stdout);
  assert.equal(String(json.rows[0][0]), "19");
  assert.equal(results[0].inputRows, 2);
  assert.deepEqual(results[0].result, json);
  const bad = await vm.exec("/bin/sh", ["-c", `moon-sql 'SELECT * FROM missing' </dev/null`]);
  assert.notEqual(bad.exitCode, 0);
  assert.ok(bad.stderr.trim());
  assert.equal(results.at(-1).result.ok, false);
  const invalidBench = await vm.exec("moon-sql-bench", ["topn", "100.5"]);
  assert.notEqual(invalidBench.exitCode, 0);
  assert.match(invalidBench.stderr, /Usage: moon-sql-bench/);
});
