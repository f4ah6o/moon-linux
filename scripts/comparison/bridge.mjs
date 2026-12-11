import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const guest = fileURLToPath(new URL("./guest.mjs", import.meta.url));
const binary = (b) => Buffer.from(b, "base64");

function call(request) {
  // PortableEngine's runner is synchronous; let an isolated Node process
  // drive the asynchronous upstream VM without blocking its own event loop.
  const child = spawnSync(process.execPath, [guest], {
    input: JSON.stringify(request),
    encoding: "utf8",
    timeout: 120_000,
    killSignal: "SIGKILL",
    maxBuffer: 8 * 1024 * 1024,
    windowsHide: true,
  });
  if (child.error) throw child.error;
  if (child.status !== 0) {
    throw new Error("Alpine guest runner failed (" + (child.signal ?? child.status) + "): " + child.stderr);
  }
  return JSON.parse(child.stdout);
}

globalThis.moonLinuxAlpine = Object.freeze({
  shellBinary: () => binary(call({ mode: "binary" }).binary),
  run: (elf, args, stdin) => {
    const result = call({
      mode: "exec",
      binary: Buffer.from(elf).toString("base64"),
      args,
      stdin: Buffer.from(stdin).toString("base64"),
    });
    return {
      exitCode: result.exitCode,
      stdout: binary(result.stdout),
      stderr: binary(result.stderr),
    };
  },
});
