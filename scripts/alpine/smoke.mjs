import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { createKernel, fetchDistro } from "unkernel/node";

const [mode, ...rest] = process.argv.slice(2);
if (rest.length || (mode !== undefined && mode !== "--setup")) {
  throw new Error("Usage: node scripts/alpine/smoke.mjs [--setup]");
}
process.env.UNKERNEL_CACHE_DIR ??= fileURLToPath(new URL("./.cache/", import.meta.url));
// Use the release selected by the lockfile, not an ambient image mirror.
delete process.env.UNKERNEL_RELEASE_URL;

const timeout = setTimeout(() => {
  console.error("Timed out preparing or running the Alpine guest (120 s).");
  process.exit(124);
}, 120_000);

try {
  const distro = await fetchDistro("alpine");
  const expected = "dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a";
  const actual = createHash("sha256").update(await readFile(distro)).digest("hex");
  assert.equal(actual, expected, "Unexpected Alpine image SHA-256");
  if (mode === "--setup") {
    console.log("Verified Alpine image:", distro);
  } else {
    // Intentionally no guest network, host mounts, or persistent guest disk.
    const vm = await createKernel({ distro });
    try {
      const result = await vm.exec("/bin/sh", [
        "-ec",
        '. /etc/os-release; test "$ID" = alpine; test "$(apk --print-arch)" = aarch64; echo hello',
      ]);
      assert.equal(result.exitCode, 0, String(result.stderr));
      assert.equal(result.stdout, "hello\n");

      const failure = await vm.exec("/bin/sh", ["-c", "exit 23"]);
      assert.equal(failure.exitCode, 23);
      console.log("PASS: Alpine aarch64 /bin/sh printed hello and returned exit codes 0 and 23.");
    } finally {
      vm.stop();
    }
  }
} finally {
  clearTimeout(timeout);
}
