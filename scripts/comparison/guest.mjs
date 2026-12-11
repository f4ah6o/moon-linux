import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createKernel } from "../alpine/node_modules/unkernel/dist/node.mjs";
import { verifiedAlpineImage } from "../alpine/image.mjs";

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
    const hash = request.args[1]?.includes('sha256sum /tmp/zeros');
    if (hash) {
      const prep = await vm.exec('/bin/sh', ['-ec','dd if=/dev/zero of=/tmp/zeros bs=1048576 count=1; test "$(wc -c </tmp/zeros)" -eq 1048576']);
      assert.equal(prep.exitCode,0,String(prep.stderr));
    }
    const t = hash && process.hrtime.bigint();
    const result = await vm.exec("/bin/sh", request.args, {
      input: Buffer.from(request.stdin, "base64"),
      encoding: "buffer",
    });
    if (hash) writeFileSync(process.env.COMPARISON_TIME_FILE, `${Number(process.hrtime.bigint()-t)/1e6}\n`, { flag: 'wx' });
    console.log(JSON.stringify({
      exitCode: result.exitCode ?? 125,
      stdout: Buffer.from(result.stdout).toString("base64"),
      stderr: Buffer.from(result.stderr).toString("base64"),
    }));
  }
} finally {
  vm.stop();
}
