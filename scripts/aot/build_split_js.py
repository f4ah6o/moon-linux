#!/usr/bin/env python3
"""
Split-ESM JS builder for wasm2moon-generated moon-linux projects.

Compiles each `chunk_NNN` independently to a standalone ES module
(`_split_js/chunk_NNN.mjs`) via `moonc link-core -target js -js-format esm`,
generates `_split_js/index.mjs` and `_split_js/manifest.json` for direct
loading by `docs/aot-host.mjs`.

Flags:
  --async
      Perform call-graph reachability analysis from suspending host imports
      (`unkernel_wasm_switch_to`, `unkernel_wasm_snapshot_point`,
      `wasi_snapshot_preview1_{poll_oneoff,sched_yield,proc_exit}`), convert
      only reachable functions to `async function` / conditional `await`,
      and emit a full `createRuntime` / `initRuntime` / `EXPORTS` runtime in
      `index.mjs` (plus `data.bin`). Enables booting Linux 7.x in pure JS
      without WebAssembly JSPI.
  --runtime
      Emit the full `createRuntime` / `initRuntime` / `EXPORTS` runtime and
      `data.bin` without async transformation (for synchronous modules such
      as `wland.wasm`).
  --wasm-custom-sections <path.wasm>
      Extract `target_features`, `unkernel.initrd`, `unkernel.cmdline`, and
      `unkernel.datadisk` custom sections into `<out_dir>/custom/`.
"""

import argparse
from collections import defaultdict, deque
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

MOON_HOME = os.environ.get("MOON_HOME", os.path.expanduser("~/.moon"))
MOONC = os.path.join(MOON_HOME, "bin", "moonc")
MOON_LIB = os.path.join(MOON_HOME, "lib")
JS_CORE_DIR = os.path.join(MOON_LIB, "core", "_build", "js", "release", "bundle")

SUSPENDING_IMPORTS = {
    "unkernel_wasm_switch_to",
    "unkernel_wasm_snapshot_point",
    "wasi_snapshot_preview1_poll_oneoff",
    "wasi_snapshot_preview1_sched_yield",
    "wasi_snapshot_preview1_proc_exit",
}

KEEP_CUSTOM_SECTIONS = {
    "target_features",
    "unkernel.initrd",
    "unkernel.cmdline",
    "unkernel.datadisk",
}


def run(cmd, cwd=None):
    res = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(
            f"Command failed ({res.returncode}): {' '.join(cmd[:8])}...\n"
            f"STDOUT:\n{res.stdout[-1000:]}\nSTDERR:\n{res.stderr[-1500:]}"
        )
    return res


def parse_chunk_funcs(funcs_mbt_path):
    pat = re.compile(r"^pub fn (f_\d+)\(", re.MULTILINE)
    with open(funcs_mbt_path, "r", encoding="utf-8") as f:
        return pat.findall(f.read())


def compile_chunk_js(proj_dir, mod_name, chunk_name, rt_core, split_dir, core_deps):
    funcs_path = os.path.join(proj_dir, chunk_name, "funcs.mbt")
    funcs = parse_chunk_funcs(funcs_path)
    if not funcs:
        return chunk_name, None, funcs

    chunk_core = os.path.join(
        proj_dir, "_build", "js", "debug", "build", chunk_name, f"{chunk_name}.core"
    )
    mjs_path = os.path.join(split_dir, f"{chunk_name}.mjs")
    if os.path.exists(mjs_path) and os.path.exists(chunk_core):
        if os.path.getmtime(mjs_path) >= os.path.getmtime(chunk_core):
            return chunk_name, mjs_path, funcs

    export_arg = ",".join(f"{fn}:{fn}" for fn in funcs)
    run([
        MOONC,
        "link-core",
        *core_deps,
        rt_core,
        chunk_core,
        "-main",
        f"{mod_name}/{chunk_name}",
        "-exported_functions",
        export_arg,
        "-target",
        "js",
        "-js-format",
        "esm",
        "-o",
        mjs_path,
    ])
    dts_path = os.path.join(split_dir, f"{chunk_name}.d.ts")
    if os.path.exists(dts_path):
        os.remove(dts_path)
    return chunk_name, mjs_path, funcs


def parse_register_and_runtime(proj_dir):
    with open(os.path.join(proj_dir, "boot", "register.mbt"), "r", encoding="utf-8") as f:
        reg = f.read()
    with open(os.path.join(proj_dir, "rt", "runtime.mbt"), "r", encoding="utf-8") as f:
        rt_src = f.read()
    with open(os.path.join(proj_dir, "boot", "module.mbt"), "r", encoding="utf-8") as f:
        mod_src = f.read()

    sig_lens = {}
    for m in re.finditer(r"(fn_sig_\d+):\s*FixedArray::make\((\d+),", rt_src):
        sig_lens[m.group(1)] = int(m.group(2))

    m_fs = re.search(r"func_sig:\s*FixedArray::make\((\d+),", rt_src)
    num_funcs = int(m_fs.group(1)) if m_fs else 0
    m_tbl = re.search(r"tables\s*:\s*FixedArray\[FixedArray\[Int\]\]\s*=\s*\[\s*FixedArray::make\((\d+),\s*-1\)", rt_src)
    tbl_len = int(m_tbl.group(1)) if m_tbl else 0
    m_mem = re.search(r"mem\s*:\s*Memory::new\((\d+),\s*(\d+)\)", rt_src)
    mem_initial = int(m_mem.group(1)) if m_mem else 1
    mem_max = int(m_mem.group(2)) if m_mem else 65536
    globals_types = {}
    for mg in re.finditer(r"mut\s+(g_\d+)\s*:\s*(\w+)", rt_src):
        globals_types[mg.group(1)] = mg.group(2)

    host_assigns = []
    chunk_assigns = []
    func_sig_arr = [-1] * num_funcs
    func_slot_arr = [0] * num_funcs
    table0 = [-1] * tbl_len
    data_writes = []
    globals_init = {}
    start_call = None

    for line in reg.splitlines():
        s = line.strip()
        m = re.match(r"rt\.func_sig\[(\d+)\]\s*=\s*(\d+)", s)
        if m:
            func_sig_arr[int(m.group(1))] = int(m.group(2))
            continue
        m = re.match(r"rt\.func_slot\[(\d+)\]\s*=\s*(\d+)", s)
        if m:
            func_slot_arr[int(m.group(1))] = int(m.group(2))
            continue
        m = re.match(r"rt\.(fn_sig_\d+)\[(\d+)\]\s*=\s*rt\.host\.(\w+)", s)
        if m:
            host_assigns.append((m.group(1), int(m.group(2)), m.group(3)))
            continue
        m = re.match(r"rt\.(fn_sig_\d+)\[(\d+)\]\s*=\s*@(chunk_\d+)\.(f_\d+)", s)
        if m:
            chunk_assigns.append((m.group(1), int(m.group(2)), m.group(3), m.group(4)))
            continue
        m = re.match(r"rt\.table_set\(0,\s*(\d+),\s*(\d+)\)", s)
        if m:
            table0[int(m.group(1))] = int(m.group(2))
            continue
        m = re.match(r"rt\.mem\.write_slice\((\d+),\s*data_bin,\s*(\d+),\s*(\d+)\)", s)
        if m:
            data_writes.append([int(m.group(1)), int(m.group(2)), int(m.group(3))])
            continue
        m = re.match(r"rt\.(g_\d+)\s*=\s*(-?\d+)(L)?", s)
        if m:
            globals_init[m.group(1)] = int(m.group(2))
            if m.group(1) not in globals_types:
                globals_types[m.group(1)] = "Int64" if m.group(3) else "Int"
            continue
        m = re.match(r"\(rt\.(fn_sig_\d+)\[(\d+)\]\)\(rt\)", s)
        if m:
            start_call = (m.group(1), int(m.group(2)))
            continue

    exports_fn = {}
    exports_global = {}
    cur_export = None
    for line in mod_src.splitlines():
        s = line.strip()
        m = re.match(r"pub fn Module::(\w+)\(", s)
        if m:
            name = m.group(1)
            cur_export = None if name in ("new", "snapshot", "restore") else name
            continue
        if cur_export:
            mf = re.search(r"\(self\.rt\.(fn_sig_\d+)\[(\d+)\]\)", s)
            if mf:
                exports_fn[cur_export] = [mf.group(1), int(mf.group(2))]
                cur_export = None
                continue
            mg = re.match(r"self\.rt\.(g_\d+)$", s)
            if mg:
                exports_global[cur_export] = mg.group(1)
                cur_export = None
                continue

    return {
        "sig_lens": sig_lens,
        "host_assigns": host_assigns,
        "chunk_assigns": chunk_assigns,
        "func_sig_arr": func_sig_arr,
        "func_slot_arr": func_slot_arr,
        "table0": table0,
        "data_writes": data_writes,
        "globals_init": globals_init,
        "globals_types": globals_types,
        "mem_initial": mem_initial,
        "mem_max": mem_max,
        "start_call": start_call,
        "exports_fn": exports_fn,
        "exports_global": exports_global,
    }


def apply_selective_async(split_dir, built_chunks, meta):
    sig_slot_to_fn = {}
    suspending_keys = set()
    for sig, slot, hname in meta["host_assigns"]:
        sig_slot_to_fn[(sig, slot)] = f"host.{hname}"
        if hname in SUSPENDING_IMPORTS:
            suspending_keys.add((sig, slot))
    for sig, slot, _, fname in meta["chunk_assigns"]:
        sig_slot_to_fn[(sig, slot)] = fname

    fn_def_re = re.compile(r"^(?:async )?function _M0FP\w+chunk__\d+\d+f__(\d+)\(")
    same_chunk_call_re = re.compile(r"_M0FP\w+chunk__\d+\d+f__(\d+)\(")
    tmp_sig_re = re.compile(r"^\s*const (_tmp(?:\$\d+)?)\s*=\s*rt\.(fn_sig_\d+);")
    func_slot_re = re.compile(r"^\s*const (_func(?:\$\d+)?)\s*=\s*(\d+) >>> 0 < (_tmp(?:\$\d+)?)\.length")
    func_ind_re = re.compile(r"^\s*const (_func(?:\$\d+)?)\s*=\s*")

    callers_of = defaultdict(set)
    indirect_callers = set()

    for cname in built_chunks:
        p = os.path.join(split_dir, f"{cname}.mjs")
        with open(p, "r", encoding="utf-8") as f:
            cur_fn = None
            tmp_to_sig = {}
            for line in f:
                m = fn_def_re.match(line)
                if m:
                    cur_fn = f"f_{m.group(1)}"
                    tmp_to_sig.clear()
                    continue
                if not cur_fn:
                    continue
                ms = tmp_sig_re.match(line)
                if ms:
                    tmp_to_sig[ms.group(1)] = ms.group(2)
                    continue
                mf = func_slot_re.match(line)
                if mf:
                    callee = sig_slot_to_fn.get((tmp_to_sig.get(mf.group(3)), int(mf.group(2))))
                    if callee:
                        callers_of[callee].add(cur_fn)
                    continue
                if func_ind_re.match(line):
                    indirect_callers.add(cur_fn)
                    continue
                for sc in same_chunk_call_re.finditer(line):
                    callers_of[f"f_{sc.group(1)}"].add(cur_fn)

    async_fns = set(indirect_callers)
    q = deque(list(indirect_callers) + [f"host.{h}" for h in SUSPENDING_IMPORTS])
    while q:
        node = q.popleft()
        for caller in callers_of.get(node, ()):
            if caller not in async_fns:
                async_fns.add(caller)
                q.append(caller)

    async_sig_slots = set(suspending_keys)
    for sig, slot, _, fname in meta["chunk_assigns"]:
        if fname in async_fns:
            async_sig_slots.add((sig, slot))

    call_re = re.compile(r"^(\s*)(?:([a-zA-Z0-9_$]+\.val)\s*=\s*)?(_func(?:\$\d+)?)\((.*)\);$")
    sc_stmt_re = re.compile(
        r"^(\s*)(?:([a-zA-Z0-9_$]+\.val)\s*=\s*)?(_M0FP\w+chunk__\d+\d+f__(\d+))\((.*)\);$"
    )

    for cname in built_chunks:
        p = os.path.join(split_dir, f"{cname}.mjs")
        with open(p, "r", encoding="utf-8") as f:
            lines = f.readlines()
        out_lines = []
        in_async = False
        tmp_to_sig = {}
        func_is_async = {}
        for line in lines:
            m = fn_def_re.match(line)
            if m:
                fname = f"f_{m.group(1)}"
                in_async = fname in async_fns
                tmp_to_sig.clear()
                func_is_async.clear()
                if in_async and not line.startswith("async "):
                    line = "async " + line
                out_lines.append(line)
                continue
            if in_async:
                ms = tmp_sig_re.match(line)
                if ms:
                    tmp_to_sig[ms.group(1)] = ms.group(2)
                    out_lines.append(line)
                    continue
                mf = func_slot_re.match(line)
                if mf:
                    fvar, slot_i, tvar = mf.group(1), int(mf.group(2)), mf.group(3)
                    func_is_async[fvar] = (tmp_to_sig.get(tvar), slot_i) in async_sig_slots
                    out_lines.append(line)
                    continue
                mfi = func_ind_re.match(line)
                if mfi:
                    func_is_async[mfi.group(1)] = True
                    out_lines.append(line)
                    continue
                mc = call_re.match(line)
                if mc:
                    indent, lhs, fvar, args = mc.groups()
                    if func_is_async.get(fvar, True):
                        if lhs:
                            out_lines.append(
                                f"{indent}{{ const _r = {fvar}({args}); {lhs} = _r instanceof Promise ? await _r : _r; }}\n"
                            )
                        else:
                            out_lines.append(
                                f"{indent}{{ const _r = {fvar}({args}); if (_r instanceof Promise) await _r; }}\n"
                            )
                        continue
                msc = sc_stmt_re.match(line)
                if msc:
                    indent, lhs, fn_sym, fn_num, args = msc.groups()
                    if f"f_{fn_num}" in async_fns:
                        if lhs:
                            out_lines.append(
                                f"{indent}{{ const _r = {fn_sym}({args}); {lhs} = _r instanceof Promise ? await _r : _r; }}\n"
                            )
                        else:
                            out_lines.append(
                                f"{indent}{{ const _r = {fn_sym}({args}); if (_r instanceof Promise) await _r; }}\n"
                            )
                        continue
            out_lines.append(line)
        with open(p, "w", encoding="utf-8") as f:
            f.writelines(out_lines)

    return len(async_fns)


def extract_wasm_custom_sections(wasm_path, split_dir):
    with open(wasm_path, "rb") as f:
        b = f.read()

    def read_leb(data, p):
        v = 0
        s = 0
        while True:
            x = data[p]
            p += 1
            v |= (x & 0x7F) << s
            if not (x & 0x80):
                return v, p
            s += 7

    out_dir = os.path.join(split_dir, "custom")
    os.makedirs(out_dir, exist_ok=True)
    pos = 8
    manifest = {}
    while pos < len(b):
        sec_id = b[pos]
        pos += 1
        sec_len, pos = read_leb(b, pos)
        end = pos + sec_len
        if sec_id == 0:
            nlen, p2 = read_leb(b, pos)
            name = b[p2 : p2 + nlen].decode("utf-8", errors="replace")
            if name in KEEP_CUSTOM_SECTIONS:
                payload = b[p2 + nlen : end]
                fname = name.replace(".", "_") + ".bin"
                with open(os.path.join(out_dir, fname), "wb") as f:
                    f.write(payload)
                manifest[name] = fname
        pos = end
    with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    return manifest


def generate_index_js(chunks, meta, async_mode, runtime_mode=False):
    lines = [
        "// Auto-generated by scripts/aot/build_split_js.py — wasm2moon Split-ESM runtime",
    ]
    for c in chunks:
        lines.append(f'import * as {c} from "./{c}.mjs";')
    lines.append("")
    lines.append("export const chunks = {")
    for c in chunks:
        lines.append(f"  {c},")
    lines.append("};")
    lines.append("")
    lines.append("export function registerAll(rt) {")
    for sig, slot, cname, fn in meta["chunk_assigns"]:
        lines.append(f"  rt.{sig}[{slot}] = {cname}.{fn};")
    lines.append("}")

    if async_mode or runtime_mode:
        lines.append("")
        lines.append(f"export const ASYNC_MODE = {'true' if async_mode else 'false'};")
        lines.append(f"export const MEM_INITIAL_PAGES = {meta['mem_initial']};")
        lines.append(f"export const MEM_MAX_PAGES = {meta['mem_max']};")
        lines.append("export const sigLengths = " + json.dumps(meta["sig_lens"]) + ";")
        lines.append("export const globalsInit = " + json.dumps(meta["globals_init"]) + ";")
        lines.append("export const globalsTypes = " + json.dumps(meta["globals_types"]) + ";")
        lines.append("export const dataWrites = " + json.dumps(meta["data_writes"]) + ";")
        lines.append("export const funcSig = new Int32Array(" + json.dumps(meta["func_sig_arr"]) + ");")
        lines.append("export const funcSlot = new Int32Array(" + json.dumps(meta["func_slot_arr"]) + ");")
        lines.append("export const table0 = new Int32Array(" + json.dumps(meta["table0"]) + ");")
        lines.append("export const EXPORTS = " + json.dumps(meta["exports_fn"]) + ";")
        lines.append("export const GLOBAL_EXPORTS = " + json.dumps(meta["exports_global"]) + ";")
        lines.append("")
        lines.append("export function createRuntime({ memory, host, dataBin }) {")
        lines.append("  const memData = memory")
        lines.append("    ? (memory instanceof Uint8Array ? memory : new Uint8Array(memory.buffer))")
        lines.append("    : new Uint8Array(MEM_INITIAL_PAGES * 65536);")
        lines.append("  const rt = {")
        lines.append("    mem: { data: memData, pages: memData.byteLength >> 16, max_pages: MEM_MAX_PAGES },")
        lines.append("    host,")
        lines.append("    tables: [table0.slice()],")
        lines.append("    data_segs: [],")
        lines.append("    elem_segs: [[]],")
        lines.append("    func_sig: funcSig,")
        lines.append("    func_slot: funcSlot,")
        for g, v in sorted(meta["globals_init"].items()):
            gtype = meta["globals_types"].get(g, "Int64")
            lit = f"{v}n" if gtype == "Int64" else str(v)
            lines.append(f"    {g}: {lit},")
        lines.append("  };")
        lines.append("  for (const [k, len] of Object.entries(sigLengths)) rt[k] = new Array(len);")
        for sig, slot, hname in meta["host_assigns"]:
            lines.append(f"  rt.{sig}[{slot}] = host.{hname};")
        lines.append("  registerAll(rt);")
        lines.append("  if (dataBin) {")
        lines.append("    for (const [dst, srcOff, len] of dataWrites) {")
        lines.append("      memData.set(dataBin.subarray(srcOff, srcOff + len), dst);")
        lines.append("    }")
        lines.append("  }")
        lines.append("  return rt;")
        lines.append("}")
        lines.append("")
        lines.append("export async function initRuntime(rt) {")
        if meta["start_call"]:
            sc_sig, sc_slot = meta["start_call"]
            lines.append(f"  const r = rt.{sc_sig}[{sc_slot}](rt);")
            lines.append("  if (r instanceof Promise) await r;")
        lines.append("}")

    lines.append("")
    return "\n".join(lines), len(meta["chunk_assigns"])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("proj_dir", help="wasm2moon generated MoonBit project directory")
    ap.add_argument("out_dir", nargs="?", default=None, help="Output directory (default: <proj_dir>/_split_js)")
    ap.add_argument("--async", dest="async_mode", action="store_true", help="Enable selective async/await transformation")
    ap.add_argument("--runtime", dest="runtime_mode", action="store_true", help="Emit full createRuntime/EXPORTS runtime and data.bin (sync or async)")
    ap.add_argument("--wasm-custom-sections", default=None, help="Source .wasm to extract custom sections from")
    args = ap.parse_args()

    proj_dir = os.path.abspath(args.proj_dir)
    split_dir = os.path.abspath(args.out_dir) if args.out_dir else os.path.join(proj_dir, "_split_js")
    os.makedirs(split_dir, exist_ok=True)

    with open(os.path.join(proj_dir, "moon.mod"), encoding="utf-8") as f:
        m = re.search(r'name\s*=\s*"([^"]+)"', f.read())
    mod_name = m.group(1)

    chunks = sorted(
        os.path.basename(p)
        for p in glob.glob(os.path.join(proj_dir, "chunk_*"))
        if os.path.isdir(p)
    )
    print(f"[split-js] Project: {mod_name} ({len(chunks)} chunks, async={args.async_mode}) -> {split_dir}")

    t0 = time.time()
    rt_core = os.path.join(proj_dir, "_build", "js", "debug", "build", "rt", "rt.core")
    stale_pkgs = []
    if not os.path.exists(rt_core):
        stale_pkgs.append("rt")
    for c in chunks:
        c_core = os.path.join(proj_dir, "_build", "js", "debug", "build", c, f"{c}.core")
        c_src = os.path.join(proj_dir, c, "funcs.mbt")
        if not os.path.exists(c_core) or os.path.getmtime(c_core) < os.path.getmtime(c_src):
            stale_pkgs.append(c)
    if stale_pkgs:
        print(f"[split-js] Building {len(stale_pkgs)} missing/stale JS .core files...")
        run(["moon", "build", "--target", "js", *stale_pkgs], cwd=proj_dir)

    core_deps = [
        os.path.join(JS_CORE_DIR, pkg, f"{pkg}.core")
        for pkg in ["builtin", "int", "int64", "uint", "uint64", "float", "double", "ref"]
        if os.path.exists(os.path.join(JS_CORE_DIR, pkg, f"{pkg}.core"))
    ]

    print(f"[split-js] Compiling {len(chunks)} chunks independently to ESM .mjs ...")
    workers = min(4, os.cpu_count() or 2)
    built_chunks = []
    total_funcs = 0
    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = {
            ex.submit(compile_chunk_js, proj_dir, mod_name, c, rt_core, split_dir, core_deps): c
            for c in chunks
        }
        done = 0
        for fut in as_completed(futs):
            cname, mjs_path, funcs = fut.result()
            done += 1
            if mjs_path:
                built_chunks.append(cname)
                total_funcs += len(funcs)
            if done % 16 == 0 or done == len(chunks):
                print(f"  compiled {done}/{len(chunks)} chunks ({time.time() - t0:.1f}s)")

    built_chunks.sort()
    n_assigns = 0
    async_count = 0
    reg_mbt_path = os.path.join(proj_dir, "boot", "register.mbt")
    if os.path.exists(reg_mbt_path):
        meta = parse_register_and_runtime(proj_dir)
        emit_runtime = args.async_mode or args.runtime_mode
        if args.async_mode:
            print("[split-js] Applying selective async/await transformation...")
            async_count = apply_selective_async(split_dir, built_chunks, meta)
            print(f"  colored {async_count}/{total_funcs} functions as async ({time.time() - t0:.1f}s)")
        if emit_runtime:
            data_bin = os.path.join(proj_dir, "data.bin")
            if os.path.exists(data_bin):
                shutil.copy2(data_bin, os.path.join(split_dir, "data.bin"))
        index_js, n_assigns = generate_index_js(built_chunks, meta, args.async_mode, args.runtime_mode)
        with open(os.path.join(split_dir, "index.mjs"), "w", encoding="utf-8") as f:
            f.write(index_js)

    custom_manifest = None
    if args.wasm_custom_sections:
        custom_manifest = extract_wasm_custom_sections(args.wasm_custom_sections, split_dir)
        print(f"[split-js] Extracted custom sections: {list(custom_manifest.keys())}")

    manifest = {
        "module": mod_name,
        "format": "wasm2moon-split-esm-async" if args.async_mode else "wasm2moon-split-esm",
        "async": args.async_mode,
        "asyncFuncs": async_count,
        "chunks": built_chunks,
        "totalFuncs": total_funcs,
        "registrations": n_assigns,
        "entry": "./index.mjs",
        "dataBin": "./data.bin" if (args.async_mode or args.runtime_mode) else None,
        "customSections": "./custom/manifest.json" if custom_manifest else None,
    }
    with open(os.path.join(split_dir, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")

    print(
        f"[split-js] SUCCESS! Generated {len(built_chunks)} ESM chunks "
        f"({total_funcs} funcs, {n_assigns} registrations, async={async_count}) "
        f"in {time.time() - t0:.1f}s -> {split_dir}"
    )


if __name__ == "__main__":
    main()
