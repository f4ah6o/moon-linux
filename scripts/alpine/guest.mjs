import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createKernel } from "unkernel/node";
import { verifiedAlpineImage } from "./image.mjs";

const request = JSON.parse(readFileSync(0, "utf8"));
const vm = await createKernel({ distro: await verifiedAlpineImage() });
try {
  const shell = await vm.exec("/bin/cat", ["/bin/sh"], { encoding: "buffer" });
  assert.equal(shell.exitCode, 0, String(shell.stderr));
  const binary = Buffer.from(shell.stdout);
  if (request.mode === "binary") {
    console.log(JSON.stringify({ binary: binary.toString("base64") }));
  } else {
    assert.equal(request.mode, "exec");
    assert.deepEqual(binary, Buffer.from(request.binary, "base64"), "VFS /bin/sh differs from the guest executable");
    const result = await vm.exec("/bin/sh", request.args, {
      input: Buffer.from(request.stdin, "base64"),
      encoding: "buffer",
    });
    console.log(JSON.stringify({
      exitCode: result.exitCode ?? 125,
      stdout: Buffer.from(result.stdout).toString("base64"),
      stderr: Buffer.from(result.stderr).toString("base64"),
    }));
  }
} finally {
  vm.stop();
}
