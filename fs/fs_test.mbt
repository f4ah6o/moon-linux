///|
test "memfs basic operations and clone" {
  let fs = @fs.MemFs::new()
  fs.write_file("/etc/alpine-release", b"3.24.0\n", mode=0o644)
  assert_eq(fs.read_file("/etc/alpine-release"), b"3.24.0\n")
  let snap = fs.clone()
  fs.write_file("/etc/alpine-release", b"modified", mode=0o644)
  assert_eq(snap.read_file("/etc/alpine-release"), b"3.24.0\n")
}

///|
test "overlayfs copy-on-write and whiteout" {
  let lower = @fs.MemFs::new()
  lower.write_file("/etc/os-release", b"ID=alpine\n", mode=0o644)
  lower.write_file("/tmp/old", b"old", mode=0o644)
  let overlay = @fs.OverlayFs::new(lower)
  assert_eq(overlay.read_file("/etc/os-release"), b"ID=alpine\n")
  overlay.write_file("/etc/os-release", b"ID=moon-linux\n", mode=0o644)
  assert_eq(overlay.read_file("/etc/os-release"), b"ID=moon-linux\n")
  assert_eq(lower.read_file("/etc/os-release"), b"ID=alpine\n")
  overlay.remove("/tmp/old")
  assert_false(overlay.exists("/tmp/old"))
  assert_true(lower.exists("/tmp/old"))
}

///|
test "hostdir confines traversal escapes" {
  let host = @fs.HostDir::new("/srv/sandbox", read_only=false)
  assert_eq(host.resolve("a/b/../c.txt"), "/srv/sandbox/a/c.txt")
  let escaped = try {
    let _ = host.resolve("../../etc/passwd")
    false
  } catch {
    @fs.FsError::EscapeAttempt(_) => true
    _ => false
  }
  assert_true(escaped)
}
