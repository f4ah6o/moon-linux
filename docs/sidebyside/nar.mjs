// Nix ARchive (NAR) parser, NAR listings (<digest>.ls), and Nix base-32 hash verification.
// Adapted from michidk/sidebyside (MIT OR Apache-2.0, Copyright (c) 2026 Michael Lohr).

const join = (dir, name) => (dir === "" ? name : `${dir}/${name}`);

export function parseNar(nar) {
  const view = new DataView(nar.buffer, nar.byteOffset, nar.byteLength);
  const text = new TextDecoder();
  let at = 0;
  const bytes = () => {
    const length = Number(view.getBigUint64(at, true));
    const out = nar.subarray(at + 8, at + 8 + length);
    at += 8 + Math.ceil(length / 8) * 8;
    return out;
  };
  const str = () => text.decode(bytes());
  const expect = (want) => {
    const got = str();
    if (got !== want) throw new Error(`bad NAR: expected "${want}", got "${got.slice(0, 40)}"`);
  };
  const tree = new Map();

  function node(path) {
    expect("(");
    expect("type");
    const type = str();
    if (type === "regular") {
      let executable = false;
      let tag = str();
      if (tag === "executable") {
        expect("");
        executable = true;
        tag = str();
      }
      if (tag !== "contents") throw new Error(`bad NAR: expected "contents", got "${tag}"`);
      const data = bytes();
      tree.set(path, { type: "file", size: data.length, executable, data });
      expect(")");
    } else if (type === "symlink") {
      expect("target");
      tree.set(path, { type: "symlink", target: str() });
      expect(")");
    } else if (type === "directory") {
      const entries = [];
      tree.set(path, { type: "dir", entries });
      for (let tag = str(); tag !== ")"; tag = str()) {
        if (tag !== "entry") throw new Error(`bad NAR: expected "entry", got "${tag}"`);
        expect("(");
        expect("name");
        const name = str();
        if (!name || name === "." || name === ".." || name.includes("/")) {
          throw new Error(`bad NAR: entry name "${name}"`);
        }
        expect("node");
        entries.push(name);
        node(join(path, name));
        expect(")");
      }
    } else {
      throw new Error(`bad NAR: node type "${type}"`);
    }
  }

  expect("nix-archive-1");
  node("");
  return tree;
}

export function parseListing(listing) {
  const tree = new Map();
  const walk = (path, n) => {
    if (n.type === "regular") {
      tree.set(path, { type: "file", size: n.size ?? 0, executable: n.executable === true });
    } else if (n.type === "symlink") {
      tree.set(path, { type: "symlink", target: n.target ?? "" });
    } else if (n.type === "directory") {
      const names = Object.keys(n.entries ?? {});
      tree.set(path, { type: "dir", entries: names });
      for (const name of names) walk(join(path, name), n.entries[name]);
    } else {
      throw new Error(`bad listing: node type "${n.type}"`);
    }
  };
  walk("", listing.root);
  return tree;
}

const NIX32 = "0123456789abcdfghijklmnpqrsvwxyz";

export function nix32Decode(s) {
  const out = new Uint8Array(Math.floor((s.length * 5) / 8));
  for (let n = 0; n < s.length; n++) {
    const char = s.charAt(s.length - 1 - n);
    const digit = NIX32.indexOf(char);
    if (digit < 0) throw new Error(`bad nix32 character "${char}"`);
    const bit = n * 5;
    const i = bit >> 3;
    const j = bit & 7;
    out[i] = out[i] | ((digit << j) & 0xff);
    if (i + 1 < out.length) out[i + 1] = out[i + 1] | (digit >> (8 - j));
    else if (digit >> (8 - j)) throw new Error("bad nix32: value too large");
  }
  return out;
}

export async function checkHash(data, hash, what) {
  const [algo, digest = ""] = hash.split(":");
  if (algo !== "sha256") throw new Error(`${what}: unsupported hash ${algo}`);
  const actual = new Uint8Array(await crypto.subtle.digest("SHA-256", data));
  const expected = nix32Decode(digest);
  if (actual.length !== expected.length || actual.some((b, i) => b !== expected[i])) {
    throw new Error(`${what}: hash mismatch`);
  }
}
