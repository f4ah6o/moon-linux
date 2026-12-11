///|
type GuestResult

///|
extern "js" fn shell_binary() -> Bytes =
  #| () => globalThis.moonLinuxAlpine.shellBinary()

///|
extern "js" fn run_guest_shell(
  binary : Bytes,
  args : FixedArray[String],
  stdin : Bytes,
) -> GuestResult =
  #| (binary, args, stdin) => globalThis.moonLinuxAlpine.run(binary, args, stdin)

///|
extern "js" fn GuestResult::exit_code(self : GuestResult) -> Int32 =
  #| (result) => result.exitCode

///|
extern "js" fn GuestResult::stdout(self : GuestResult) -> Bytes =
  #| (result) => result.stdout

///|
extern "js" fn GuestResult::stderr(self : GuestResult) -> Bytes =
  #| (result) => result.stderr

///|
extern "js" fn bench_mode() -> String =
  #| () => process.argv[2] || 'startup'

///|
extern "js" fn emit(data : Bytes) -> Unit =
  #| (data) => {process.stdout.write(Buffer.from(data))}

///|
fn smoke() -> Unit raise {
  let root = @fs.MemFs::new()
  root.write_file("/bin/sh", shell_binary(), mode=0o755)
  let engine = @engine.PortableEngine::new({
    on_console_write: fn(_) { () },
    offload: @offload.OffloadRegistry::new(),
    binfmt: @binfmt.BinfmtWasmRegistry::new(),
    network: @net.Network::new(),
  })
  engine.boot(65536, "")
  defer engine.close()
  // This narrowly scoped runner accepts only the pinned image's shell. It
  // does not imply that the MoonBit VFS is mounted or that env is forwarded.
  engine.set_kwemu_runner(fn(path, binary, args, env, stdin, _vfs) {
    if path != "/bin/sh" || !env.is_empty() {
      return {
        exit_code: 125,
        stdout: b"",
        stderr: b"Alpine smoke runner only accepts /bin/sh with the default guest environment",
        path_taken: @engine.ExecPath::EmulatedKwemu,
      }
    }
    let result = run_guest_shell(
      binary,
      FixedArray::makei(args.length(), i => args[i]),
      stdin,
    )
    {
      exit_code: result.exit_code(),
      stdout: result.stdout(),
      stderr: result.stderr(),
      path_taken: @engine.ExecPath::EmulatedKwemu,
    }
  })
  if bench_mode() == "startup" {
    let r = engine.exec("/bin/sh", ["-c", "printf ok"], [], b"", root)
    assert_true(r.path_taken is EmulatedKwemu)
    assert_eq(r.stdout, b"ok")
    assert_eq(r.stderr, b"")
    assert_eq(r.exit_code, 0)
    emit(r.stdout)
    return
  }
  if bench_mode() == "hash" {
    let r = engine.exec(
      "/bin/sh",
      [
        "-c", "i=0; while [ \"$i\" -lt 32 ]; do sha256sum /tmp/zeros || exit; i=$((i+1)); done",
      ],
      [],
      b"",
      root,
    )
    assert_true(r.path_taken is EmulatedKwemu)
    assert_eq(r.stderr, b"")
    assert_eq(r.exit_code, 0)
    emit(r.stdout)
    return
  }
  let ok = engine.exec(
    "/bin/sh",
    [
      "-ec", ". /etc/os-release; test \"$ID\" = alpine; test \"$(apk --print-arch)\" = aarch64; echo hello; f=$(mktemp); cat >\"$f\"; cat \"$f\"; rm \"$f\"; test ! -e \"$f\"",
    ],
    [],
    b"\x00\xff\x0a",
    root,
  )
  assert_true(ok.path_taken is EmulatedKwemu)
  assert_eq(ok.exit_code, 0)
  assert_eq(ok.stdout, b"hello\n\x00\xff\x0a")
  assert_eq(ok.stderr, b"")
  let failure = engine.exec(
    "/bin/sh",
    ["-c", "echo guest-error >&2; exit 23"],
    [],
    b"",
    root,
  )
  assert_eq(failure.exit_code, 23)
  assert_eq(failure.stdout, b"")
  assert_eq(failure.stderr, b"guest-error\n")
}

///|
fn main {
  smoke() catch {
    e => abort("Real Alpine shell smoke failed: \{e}")
  }
  if bench_mode() == "check" {
    println("PASS")
  }
}
