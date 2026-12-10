import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { fetchDistro } from "unkernel/node";

export async function verifiedAlpineImage() {
  process.env.UNKERNEL_CACHE_DIR ??= fileURLToPath(new URL("./.cache/", import.meta.url));
  // Always select the release in the lockfile, not an ambient image mirror.
  delete process.env.UNKERNEL_RELEASE_URL;
  const distro = await fetchDistro("alpine");
  const expected = "dc82c43f120ba8e0ff9444dc80da489519c8e97fcd9c979b99630e12f297046a";
  const actual = createHash("sha256").update(await readFile(distro)).digest("hex");
  assert.equal(actual, expected, "Unexpected Alpine image SHA-256");
  return distro;
}
