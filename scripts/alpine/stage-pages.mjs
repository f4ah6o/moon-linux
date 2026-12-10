import { cp, mkdir } from "node:fs/promises";
import { verifiedAlpineImage } from "./image.mjs";

const packageDir = new URL("./node_modules/unkernel/", import.meta.url);
const dir = new URL("../../docs/vendor/unkernel/", import.meta.url);
const image = await verifiedAlpineImage();
await mkdir(dir, { recursive: true });
for (const name of ["dist", "LICENSE", "LICENSE-MIT", "THIRD-PARTY.md"]) {
  await cp(new URL(name, packageDir), new URL(name, dir), { recursive: true });
}
await cp(image, new URL("alpine.erofs", dir));
