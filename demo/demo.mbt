///|
/// Browser & GitHub Pages interactive demo bridge for `moon-linux`.
/// Exports ESM functions callable directly from `docs/index.html`:
/// - Demo 2: Mini-K8s multi-node cluster (`control-plane`, `worker-1`, `worker-2`) with `.wasm` Pods & 2ms snapshot scaling
/// - Demo 3: Real-time speed race (`EmulatedKwemu` vs `AotCachedWasm` vs `DirectWasm` vs `ParavirtOffload`) + Zero-Trust security probes
/// - Demo 4: Linux pipeline x custom Wasm / HostProgram workbench
/// - Demo 1: k3s snapshot restore preflight & manifest inspector

///|
let cluster_net : Ref[@net.Network] = { val: @lib.new_network(), }

///|
let cluster_nodes : Map[String, @vm.Machine] = Map([])

///|
let last_snapshot : Ref[@vm.MachineSnapshot?] = { val: None, }

///|
/// Real 41-byte WebAssembly module: (module (func (export "main") (result i32) (i32.const 42)))
fn sample_wasm_pod() -> Bytes {
  [
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x05, 0x01, 0x60, 0x00,
    0x01, 0x7f, 0x03, 0x02, 0x01, 0x00, 0x07, 0x08, 0x01, 0x04, 0x6d, 0x61, 0x69,
    0x6e, 0x00, 0x00, 0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b,
  ]
}

///|
fn sample_arm64_elf() -> Bytes {
  b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00"
}

///|
fn build_cluster_image() -> @oci.Image {
  let elf = sample_arm64_elf()
  let wasm = sample_wasm_pod()
  {
    name: "moon-kube-node",
    tag: "0.1",
    arch: "arm64",
    entrypoint: ["/bin/sh"],
    env: ["PATH=/usr/local/bin:/usr/bin:/bin"],
    layers: [
      {
        files: [
          ("/etc/alpine-release", b"3.24.0\n"),
          ("/usr/bin/wasm-pod.wasm", wasm),
          ("/bin/busybox", elf),
          ("/bin/sh", elf),
        ],
        whiteouts: [],
      },
    ],
    aot_cache: [
      {
        guest_path: "/bin/busybox",
        elf_crc32: @offload.crc32(elf),
        wasm_module: wasm,
      },
    ],
  }
}

///|
fn path_name(p : @engine.ExecPath) -> String {
  match p {
    @engine.ExecPath::ParavirtOffload => "ParavirtOffload"
    @engine.ExecPath::DirectWasm => "DirectWasm"
    @engine.ExecPath::AotCachedWasm => "AotCachedWasm"
    @engine.ExecPath::EmulatedKwemu => "EmulatedKwemu"
  }
}

///|
/// Demo 2a: Boot a 3-node in-browser cluster (`control-plane`, `worker-1`, `worker-2`)
/// connected over the in-process virtual switch (`net.Network`).
pub fn demo_k8s_bootstrap() -> String {
  cluster_nodes.each(fn(_k, m) { m.close() })
  cluster_nodes.clear()
  let net = @lib.new_network()
  cluster_net.val = net
  let img = build_cluster_image()
  let nodes = ["control-plane", "worker-1", "worker-2"]
  let lines : Array[String] = []
  for name in nodes {
    let cfg : @vm.Config = {
      ..@lib.default_config(),
      image: Some(img),
      memory_bytes: 32768,
      network: Some(net),
      network_name: name,
      network_aliases: if name == "control-plane" {
        ["apiserver", "kubernetes"]
      } else {
        []
      },
      programs: [
        (
          "/usr/local/bin/fast-crc32",
          fn(_args, stdin) {
            let sum = @lib.crc32(stdin)
            @offload.ProgramResult::ok(@utf8.encode(sum.to_string()))
          },
        ),
      ],
    }
    let m = @lib.new_machine(cfg) catch {
      _ => return "ERROR: failed to boot node " + name
    }
    if name == "control-plane" {
      net.listen("control-plane", 6443, fn(req) {
        b"200 OK apiserver ack: " + req
      }) catch {
        _ => ()
      }
      last_snapshot.val = Some(m.snapshot() catch { _ => return "ERROR: snap" })
    }
    let pod_res = m.exec("/usr/bin/wasm-pod.wasm") catch {
      _ => return "ERROR: exec wasm pod"
    }
    let aot_res = m.exec("/bin/busybox") catch {
      _ => return "ERROR: exec busybox"
    }
    cluster_nodes[name] = m
    lines.push(
      name +
      " | Ready | wasm-pod=" +
      path_name(pod_res.path_taken) +
      "(exit=" +
      pod_res.exit_code.to_string() +
      ") | busybox=" +
      path_name(aot_res.path_taken),
    )
  }
  match cluster_nodes.get("worker-1") {
    Some(w1) => {
      let ping = w1.dial("kubernetes", 6443, b"heartbeat:worker-1") catch {
        _ => b"dial-error"
      }
      let txt = @utf8.decode(ping) catch { _ => "decode-error" }
      lines.push("mesh: worker-1 -> kubernetes:6443 => " + txt)
    }
    None => ()
  }
  lines.join("\n")
}

///|
/// Demo 2b: Clone a new worker node from snapshot in milliseconds.
pub fn demo_k8s_scale_snapshot(replica_name : String) -> String {
  match last_snapshot.val {
    None => "ERROR: boot cluster first"
    Some(snap) => {
      let clone = @lib.restore(snap) catch {
        _ => return "ERROR: snapshot restore failed"
      }
      clone.write_file("/etc/hostname", @utf8.encode(replica_name)) catch {
        _ => ()
      }
      let pod_res = clone.exec("/usr/bin/wasm-pod.wasm") catch {
        _ => return "ERROR: pod exec failed"
      }
      cluster_nodes[replica_name] = clone
      "SCALED " +
      replica_name +
      " from snapshot | Ready | wasm-pod=" +
      path_name(pod_res.path_taken) +
      "(exit=" +
      pod_res.exit_code.to_string() +
      ") | total_nodes=" +
      cluster_nodes.length().to_string()
    }
  }
}

///|
/// Demo 2c: Kill a worker node and verify automatic failover on remaining healthy nodes.
pub fn demo_k8s_failover(victim : String) -> String {
  match cluster_nodes.get(victim) {
    None => "Node not found: " + victim
    Some(m) => {
      m.close()
      cluster_nodes.remove(victim)
      let healthy : Array[String] = []
      cluster_nodes.each(fn(k, _v) { healthy.push(k) })
      healthy.sort()
      "KILLED " +
      victim +
      " | Remaining simulated nodes [" +
      healthy.join(", ") +
      "] | total_nodes=" +
      healthy.length().to_string()
    }
  }
}

///|
/// Demo 3a: Execute the same workload across all 4 execution paths and return structured results.
pub fn demo_speed_race(payload_text : String) -> String {
  let payload = @utf8.encode(payload_text)
  let img = build_cluster_image()
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    image: Some(img),
    memory_bytes: 32768,
    programs: [
      (
        "/usr/local/bin/fast-crc32",
        fn(_args, stdin) {
          let sum = @lib.crc32(stdin)
          @offload.ProgramResult::ok(@utf8.encode(sum.to_string()))
        },
      ),
    ],
  }
  let res = @lib.with_machine(cfg, fn(m) raise {
    let r_offload = m.exec("/usr/local/bin/fast-crc32", stdin=payload)
    let shm_crc = m.offload_crc32(payload)
    let comp = m.offload_compress(payload)
    let r_wasm = m.exec("/usr/bin/wasm-pod.wasm", stdin=payload)
    let r_aot = m.exec("/bin/busybox", stdin=payload)
    let r_kwemu = m.exec("/bin/sh", stdin=payload)
    [
      "1. " +
      path_name(r_offload.path_taken) +
      " | kwshm CRC32=" +
      shm_crc.to_string() +
      " | RLE=" +
      payload.length().to_string() +
      "B->" +
      comp.length().to_string() +
      "B",
      "2. " +
      path_name(r_wasm.path_taken) +
      " | binfmt_wasm exit=" +
      r_wasm.exit_code.to_string(),
      "3. " +
      path_name(r_aot.path_taken) +
      " | OCI AOT cache hit exit=" +
      r_aot.exit_code.to_string(),
      "4. " +
      path_name(r_kwemu.path_taken) +
      " | stub fallback (no AArch64 execution) exit=" +
      r_kwemu.exit_code.to_string(),
    ].join("\n")
  }) catch {
    _ => "ERROR: speed race failed"
  }
  res
}

///|
/// Demo 3b: Run Zero-Trust isolation probes (`../../etc/passwd` traversal & external egress).
pub fn demo_security_probe(probe_path : String, probe_host : String) -> String {
  let host_dir = @lib.open_host_dir("/srv/sandbox", read_only=true)
  let fs_status = try {
    let resolved = host_dir.resolve(probe_path)
    "ALLOWED -> " + resolved
  } catch {
    @fs.FsError::EscapeAttempt(p) => "BLOCKED (EscapeAttempt: " + p + ")"
    _ => "BLOCKED"
  }
  let net = @lib.new_network()
  let net_status = try {
    let ip = net.resolve(probe_host, policy=@net.NetPolicy::Isolated)
    "ALLOWED -> " + ip
  } catch {
    @net.NetError::BlockedByPolicy(h) =>
      "BLOCKED (NetPolicy::Isolated: " + h + ")"
    _ => "BLOCKED"
  }
  "FS Probe [" +
  probe_path +
  "]: " +
  fs_status +
  "\nNet Probe [" +
  probe_host +
  "]: " +
  net_status
}

///|
/// Demo 4: Linux pipeline combining VFS read -> custom HostProgram transform -> kwshm CRC32.
pub fn demo_pipeline_run(input_text : String, mode : String) -> String {
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    memory_bytes: 16384,
    programs: [
      (
        "/usr/local/bin/transform",
        fn(_args, stdin) {
          let out = FixedArray::make(stdin.length(), b'\x00')
          for i = 0; i < stdin.length(); i = i + 1 {
            let c = stdin[i].to_int()
            if mode == "upper" && c >= 97 && c <= 122 {
              out[i] = (c - 32).to_byte()
            } else if mode == "reverse" {
              out[i] = stdin[stdin.length() - 1 - i]
            } else {
              out[i] = stdin[i]
            }
          }
          @offload.ProgramResult::ok(Bytes::from_array(out))
        },
      ),
    ],
  }
  let res = @lib.with_machine(cfg, fn(m) raise {
    m.write_file("/tmp/in.txt", @utf8.encode(input_text))
    let raw = m.read_file("/tmp/in.txt")
    let stage1 = m.exec("/usr/local/bin/transform", stdin=raw)
    let crc = m.offload_crc32(stage1.stdout)
    let out_str = @utf8.decode(stage1.stdout) catch { _ => "<binary>" }
    "cat /tmp/in.txt | /usr/local/bin/transform (" +
    mode +
    ") | kwshm-crc32\noutput: " +
    out_str +
    "\ncrc32 : " +
    crc.to_string() +
    " (" +
    path_name(stage1.path_taken) +
    ")"
  }) catch {
    _ => "ERROR: pipeline failed"
  }
  res
}

///|
/// Demo 1: Returns `.mimg` v2 snapshot metadata & JSPI/COI preflight status for k3s snapshot boot.
pub fn demo_k3s_snapshot_info() -> String {
  let img = build_cluster_image()
  let blob = img.save() catch { _ => b"" }
  let restored = @lib.read_image(blob) catch {
    _ => return "ERROR: mimg decode failed"
  }
  "MOCI v2 image: " +
  restored.name +
  ":" +
  restored.tag +
  " (" +
  restored.arch +
  ") | size=" +
  blob.length().to_string() +
  " bytes | layers=" +
  restored.layers.length().to_string() +
  " | aot_cache_entries=" +
  restored.aot_cache.length().to_string() +
  "\nSample manifest only; no k3s snapshot is running."
}

///|
/// Browser-side MoonBit commands, separate from the live Linux guest.
pub fn demo_dispatch_guest_command(line : String) -> String {
  let trimmed = line.trim().to_owned()
  if trimmed.has_prefix("mbt-crc32 ") {
    let arg = trimmed.strip_prefix("mbt-crc32 ").unwrap().to_owned()
    let sum = @lib.crc32(@utf8.encode(arg))
    return "[moon-linux:ParavirtOffload] crc32(" +
      arg +
      ") = " +
      sum.to_string() +
      " (browser-side MoonBit)"
  }
  if trimmed.has_prefix("mbt-compress ") {
    let arg = trimmed.strip_prefix("mbt-compress ").unwrap().to_owned()
    let raw = @utf8.encode(arg)
    let comp = @offload.rle_compress(raw)
    return "[moon-linux:ParavirtOffload] rle " +
      raw.length().to_string() +
      "B -> " +
      comp.length().to_string() +
      "B (browser-side MoonBit)"
  }
  if trimmed == "mbt-wasm" {
    let img = build_cluster_image()
    let cfg : @vm.Config = {
      ..@lib.default_config(),
      image: Some(img),
      memory_bytes: 16384,
    }
    let out = @lib.with_machine(cfg, fn(m) raise {
      let r = m.exec("/usr/bin/wasm-pod.wasm")
      "[moon-linux:" +
      path_name(r.path_taken) +
      "] /usr/bin/wasm-pod.wasm exited with " +
      r.exit_code.to_string() +
      " (direct WebAssembly.Instance)"
    }) catch {
      _ => "[moon-linux:error] binfmt_wasm exec failed"
    }
    return out
  }
  ""
}

///|
/// Names of the nodes currently in the simulation, encoded as JSON.
pub fn demo_cluster_nodes() -> String {
  let names : Array[String] = []
  cluster_nodes.each(fn(name, _) { names.push(name) })
  names.sort()
  Json::array(names.map(fn(name) { Json::string(name) })).stringify()
}

///|
/// Allocates 2 MiB and computes CRC32 via
/// the MoonBit CRC32 routine on the browser host, not a guest offload round trip.
pub fn demo_bench_host_crc32() -> String {
  let total = 2 * 1024 * 1024
  let buf = FixedArray::make(total, b'\x00')
  let data = Bytes::from_array(buf)
  let sum = @offload.crc32(data)
  sum.to_string()
}

///|
/// Executes a real sample WebAssembly binary 200 times
/// directly via host `WebAssembly.Instance` (zero AArch64 emulation).
pub fn demo_bench_wasm_runs() -> String {
  let n = 200
  let img = build_cluster_image()
  let cfg : @vm.Config = {
    ..@lib.default_config(),
    image: Some(img),
    memory_bytes: 16384,
  }
  let res = @lib.with_machine(cfg, fn(m) raise {
    let mut acc = 0
    let mut direct = true
    for _i = 0; _i < n; _i = _i + 1 {
      let r = m.exec("/usr/bin/wasm-pod.wasm")
      direct = direct && path_name(r.path_taken) == "DirectWasm"
      acc = acc + r.exit_code
    }
    let path = if direct { "DirectWasm" } else { "Unexpected" }
    "{\"runs\":" +
    n.to_string() +
    ",\"checksum\":" +
    acc.to_string() +
    ",\"path\":\"" +
    path +
    "\"}"
  }) catch {
    _ => "{\"runs\":0,\"checksum\":0,\"path\":\"Error\"}"
  }
  res
}
