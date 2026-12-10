import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createReadStream, createWriteStream } from "node:fs";
import { chmod, mkdir, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { createKernel, decodeSnapshot, encodeSnapshot, nodeFs } from "unkernel/node";
import { verifiedAlpineImage } from "./image.mjs";

const args = process.argv.slice(2);
const withNode = args[0] === "--node";
const snapshot = args[0] === "--snapshot" && args[1] ? resolve(args[1]) : null;
if ((snapshot && args.length !== 2) || (!snapshot && args.length !== Number(withNode))) {
  throw new Error("Usage: node scripts/alpine/k3s-probe.mjs [--node | --snapshot OUTPUT]");
}
const tag = "v1.37.3+k3s1";
const expected = "7bbdc4f00188922273a26ab6309a9faa5ae197bd9665a2c30f9449a51693af84";
const cache = fileURLToPath(new URL("./.cache/k3s/" + tag + "/", import.meta.url));
const exe = join(cache, "k3s");

async function digest(path) {
  const hash = createHash("sha256");
  for await (const bytes of createReadStream(path)) hash.update(bytes);
  return hash.digest("hex");
}

async function prepareK3s() {
  await mkdir(cache, { recursive: true });
  try {
    assert.equal(await digest(exe), expected, "Cached K3s SHA-256 mismatch");
    return;
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  const scratch = await mkdtemp(join(cache, ".download-"));
  try {
    const url = "https://github.com/k3s-io/k3s/releases/download/" + encodeURIComponent(tag) + "/k3s-arm64";
    const response = await fetch(url, { signal: AbortSignal.timeout(60_000) });
    if (!response.ok || !response.body) throw new Error("K3s download: HTTP " + response.status);
    const file = join(scratch, "k3s");
    await pipeline(Readable.fromWeb(response.body), createWriteStream(file, { flags: "wx" }));
    assert.equal(await digest(file), expected, "Downloaded K3s SHA-256 mismatch");
    await chmod(file, 0o755);
    await rename(file, exe);
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

const deadline = setTimeout(() => {
  console.error("K3s probe exceeded its deadline.");
  process.exit(124);
}, snapshot ? 300_000 : 180_000);
let vm;
try {
  await prepareK3s();
  const distro = await verifiedAlpineImage();
  vm = await createKernel({ distro, memoryMiB: snapshot ? 1536 : 2048 });
  const mount = await vm.mount("/mnt/probe", nodeFs(cache), { readOnly: true });
  const k3s = snapshot ? "/tmp/moon-k3s" : "/mnt/probe/k3s";
  const exec = (file, args) => vm.exec(file, args, { user: "root" });
  function ok(result) {
    assert.equal(result.exitCode, 0, result.stderr);
    return result.stdout.trim();
  }
  if (snapshot) {
    ok(await exec("/bin/cp", ["/mnt/probe/k3s", k3s]));
    await mount.unmount();
  }
  console.log(ok(await exec(k3s, ["--version"])));
  console.log("cgroup v2 controllers:", ok(await exec("/bin/cat", ["/sys/fs/cgroup/cgroup.controllers"])));
  ok(await exec("/sbin/ip", ["addr", "add", "10.23.0.2/32", "dev", "lo"]));
  const flags = [
    "server", "--node-ip=10.23.0.2", "--advertise-address=10.23.0.2",
    "--bind-address=127.0.0.1", "--flannel-backend=none", "--disable-network-policy",
    "--disable=traefik,servicelb,metrics-server,coredns,local-storage",
  ];
  if (!withNode) flags.push("--disable-agent");
  let stopped;
  if (snapshot) {
    // Keep a guest-only process that does not depend on the Node SDK connection.
    const pid = ok(await exec("/bin/sh", ["-c",
      'nohup "$@" </dev/null >/tmp/moon-k3s.log 2>&1 & echo $!', "sh", k3s, ...flags]));
    console.log("Starting K3s guest process:", pid);
  } else {
    const server = await vm.spawn(k3s, flags, { user: "root", pty: false });
    const drain = async (stream) => {
      for await (const chunk of stream.pipeThrough(new TextDecoderStream())) {
        for (const line of chunk.split("\n")) {
          if (/level=fatal|Kine available|k3s is up and running/.test(line)) console.error(line);
        }
      }
    };
    const ended = Promise.all([drain(server.stdout), drain(server.stderr), server.ended]);
    void ended.then(([, , end]) => { stopped = end; }, () => {});
  }
  const kube = (...args) => exec(k3s, ["kubectl", "--request-timeout=4s", ...args]);
  const until = Date.now() + 100_000;
  while (Date.now() < until && !stopped) {
    await sleep(3000);
    if (stopped) break;
    const result = await kube("get", "--raw=/readyz");
    if (result.exitCode !== 0 || result.stdout.trim() !== "ok") continue;
    console.log("Kubernetes API /readyz: ok");
    assert.match(ok(await kube("create", "configmap", "moon-linux", "--from-literal=message=hello")), /created/);
    assert.equal(ok(await kube("get", "configmap", "moon-linux", "-o=jsonpath={.data.message}")), "hello");
    const nodes = ok(await kube("get", "nodes", "-o=name"));
    console.log("Nodes:", nodes || "(none)");
    if (withNode) {
      throw new Error("API worked, but this probe does not establish Pod readiness.");
    }
    assert.equal(nodes, "");
    console.log("PASS: real K3s API created and read a ConfigMap (no agent or Pods).");
    if (snapshot) {
      await mkdir(dirname(snapshot), { recursive: true });
      const scratch = await mkdtemp(join(dirname(snapshot), ".snapshot-"));
      const saved = join(scratch, "k3s.snap");
      try {
        const state = await vm.snapshot({ stop: true });
        await vm.exited;
        await writeFile(saved, encodeSnapshot(state), { flag: "wx" });
        vm = await createKernel({ distro, restore: decodeSnapshot(await readFile(saved)) });
        assert.equal(ok(await kube("get", "--raw=/readyz")), "ok");
        assert.equal(ok(await kube("get", "configmap", "moon-linux", "-o=jsonpath={.data.message}")), "hello");
        await rename(saved, snapshot);
        console.log("PASS: restored K3s API and the original ConfigMap:", snapshot);
      } finally {
        await rm(scratch, { recursive: true, force: true });
      }
    }
    process.exitCode = 0;
    break;
  }
  if (process.exitCode !== 0) {
    if (snapshot) {
      const log = await exec("/usr/bin/tail", ["-n", "12", "/tmp/moon-k3s.log"]).catch(() => null);
      if (log?.stdout) console.error(log.stdout);
    }
    console.error("FAIL: API smoke did not pass;", stopped ? JSON.stringify(stopped) : "readiness deadline reached");
    process.exitCode = 1;
  }
} finally {
  await vm?.stop();
  clearTimeout(deadline);
}
