import assert from "node:assert/strict";
import { createKernel } from "unkernel/node";
import { verifiedAlpineImage } from "./image.mjs";

const [mode, ...rest] = process.argv.slice(2);
if (rest.length || (mode !== undefined && mode !== "--setup")) {
  throw new Error("Usage: node scripts/alpine/smoke.mjs [--setup]");
}
const timeout = setTimeout(() => {
  console.error("Timed out preparing or running the Alpine guest (120 s).");
  process.exit(124);
}, 120_000);

try {
  const distro = await verifiedAlpineImage();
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
