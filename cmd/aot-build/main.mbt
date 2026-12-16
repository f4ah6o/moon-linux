///|
#borrow(path)
extern "C" fn ml_aot_read_file(path : Bytes) -> Bytes = "ml_aot_read_file"

///|
#borrow(path, data)
extern "C" fn ml_aot_write_file(path : Bytes, data : Bytes) -> Int32 = "ml_aot_write_file"

///|
fn parse_int_or(s : String, fallback : Int32) -> Int32 {
  let mut acc = 0
  let mut ok = false
  for ch in s {
    if ch >= '0' && ch <= '9' {
      acc = acc * 10 + (ch.to_int() - '0'.to_int())
      ok = true
    } else {
      return fallback
    }
  }
  if ok {
    acc
  } else {
    fallback
  }
}

///|
fn push_csv(dst : Array[String], raw : String) -> Unit {
  let sb = StringBuilder(capacity=raw.length())
  for ch in raw {
    if ch == ',' {
      let item = sb.to_string()
      if item.length() > 0 {
        dst.push(item)
      }
      sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  let last = sb.to_string()
  if last.length() > 0 {
    dst.push(last)
  }
}

///|
fn print_usage() -> Unit {
  println("Usage: moon run cmd/aot-build -- <input.wasm> <out_dir> [options]")
  println("Options:")
  println(
    "  --mod-name <name>         Generated MoonBit module name (default: f4ah6o/moon-linux-kernel)",
  )
  println(
    "  --chunk-size <n>          Functions per chunk package (default: 250)",
  )
  println(
    "  --override <name[,name]>  Allow overriding Wasm func by name/export",
  )
  println(
    "  --drop-overridden         Drop generated bodies of overridden funcs",
  )
  println(
    "  --fast-memory             Elide bounds checks & mem_addr for trusted workloads",
  )
  println("  --inline-data             Inline all data segments (no data.bin)")
  println(
    "  --data-threshold <bytes>  External data.bin threshold (default: 65536)",
  )
  println("  --no-dce                  Disable dead code elimination")
  println(
    "  --no-harness              Do not emit cmd/boot/ native boot harness",
  )
  println(
    "  --force-harness           Emit cmd/boot/ even for non-unkernel Wasm",
  )
}

///|
fn main {
  let args = @env.args()
  let positional : Array[String] = []
  let mut mod_name = "f4ah6o/moon-linux-kernel"
  let mut chunk_size : Int32 = 250
  let mut external_data_threshold : Int32 = 65536
  let mut enable_dce = true
  let override_funcs : Array[String] = []
  let mut drop_overridden_bodies = false
  let mut fast_memory = false
  let mut emit_boot_harness = true
  let mut force_boot_harness = false

  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      print_usage()
      return
    } else if a == "--mod-name" && i + 1 < args.length() {
      i += 1
      mod_name = args[i]
    } else if a == "--chunk-size" && i + 1 < args.length() {
      i += 1
      chunk_size = parse_int_or(args[i], 250)
    } else if a == "--override" && i + 1 < args.length() {
      i += 1
      push_csv(override_funcs, args[i])
    } else if a == "--drop-overridden" {
      drop_overridden_bodies = true
    } else if a == "--fast-memory" {
      fast_memory = true
    } else if a == "--inline-data" {
      external_data_threshold = 2147483647
    } else if a == "--data-threshold" && i + 1 < args.length() {
      i += 1
      external_data_threshold = parse_int_or(args[i], 65536)
    } else if a == "--no-dce" {
      enable_dce = false
    } else if a == "--no-harness" {
      emit_boot_harness = false
    } else if a == "--force-harness" {
      force_boot_harness = true
    } else if a.has_prefix("--") {
      println("error: unknown option " + a)
      print_usage()
      return
    } else {
      positional.push(a)
    }
    i += 1
  }

  if positional.length() < 2 {
    print_usage()
    return
  }
  let in_path = positional[0]
  let out_dir = positional[1]
  let raw = ml_aot_read_file(@utf8.encode(in_path))
  if raw.length() == 0 {
    println("error: failed to read " + in_path)
    return
  }
  println(
    "[moon-linux aot-build] Read " +
    in_path +
    " (" +
    raw.length().to_string() +
    " bytes)",
  )

  try {
    let cfg : @aot.KernelAotConfig = {
      mod_name,
      chunk_size,
      external_data_threshold,
      enable_dce,
      override_funcs,
      drop_overridden_bodies,
      fast_memory,
      emit_boot_harness,
    }
    let bundle = @aot.transpile_kernel(raw, config=cfg, force_boot_harness~)
    println("[moon-linux aot-build] Decoded: " + bundle.summary)
    for f in bundle.files {
      let full = out_dir + "/" + f.path
      let rc = ml_aot_write_file(@utf8.encode(full), @utf8.encode(f.content))
      if rc != 0 {
        println(
          "error: failed to write " + full + " (rc=" + rc.to_string() + ")",
        )
        return
      }
    }
    match bundle.data_bin {
      Some(db) => {
        let full = out_dir + "/data.bin"
        let rc = ml_aot_write_file(@utf8.encode(full), db)
        if rc != 0 {
          println(
            "error: failed to write " + full + " (rc=" + rc.to_string() + ")",
          )
          return
        }
        println(
          "[moon-linux aot-build] Wrote data.bin (" +
          db.length().to_string() +
          " bytes)",
        )
      }
      None => ()
    }
    println(
      "[moon-linux aot-build] Generated " +
      bundle.files.length().to_string() +
      " files in " +
      out_dir +
      " (chunks=" +
      bundle.stats.num_chunks.to_string() +
      ", live_funcs=" +
      bundle.stats.num_defined_funcs.to_string() +
      ", dropped_funcs=" +
      bundle.stats.num_dropped_funcs.to_string() +
      ", unkernel=" +
      bundle.is_unkernel_kernel.to_string() +
      ")",
    )
    println("[moon-linux aot-build] Next steps:")
    println(
      "  Native : WASM2MOON_OPT=-O2 python3 scripts/aot/build_split_native.py " +
      out_dir,
    )
    println(
      "  JS ESM : python3 scripts/aot/build_split_js.py " +
      out_dir +
      " " +
      out_dir +
      "/_split_js",
    )
  } catch {
    e => println("error: " + e.to_string())
  }
}
