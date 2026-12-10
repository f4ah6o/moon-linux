///|
test "oci rejects non-arm64 images" {
  let amd64 : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "amd64",
    entrypoint: ["/bin/sh"],
    env: [],
    layers: [],
    aot_cache: [],
  }
  let rejected = try {
    amd64.validate_platform()
    false
  } catch {
    @oci.OciError::UnsupportedPlatform(a) => a == "amd64"
    _ => false
  }
  assert_true(rejected)
}

///|
test "oci save and read roundtrip with rootfs layers and aot cache" {
  let img : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "arm64",
    entrypoint: ["/bin/sh"],
    env: ["PATH=/bin:/usr/bin"],
    layers: [
      {
        files: [("/etc/alpine-release", b"3.24.0\n"), ("/tmp/drop", b"x")],
        whiteouts: [],
      },
      { files: [], whiteouts: ["/tmp/drop"], },
    ],
    aot_cache: [
      {
        guest_path: "/bin/busybox",
        elf_crc32: 0x12345678U,
        wasm_module: b"\x00asm\x01\x00\x00\x00",
      },
    ],
  }
  let blob = img.save()
  let restored = @oci.Image::read(blob)
  assert_eq(restored, img)
  let rootfs = restored.build_rootfs()
  assert_eq(rootfs.read_file("/etc/alpine-release"), b"3.24.0\n")
  assert_false(rootfs.exists("/tmp/drop"))
}

///|
test "oci reads a v1 image without an AOT section" {
  // MOCI v1: alpine:3.24 on arm64, no command, env, layers, or cache.
  let v1 = b"MOCI\x01\x00\x00\x00\x06\x00\x00\x00alpine\x04\x00\x00\x003.24\x05\x00\x00\x00arm64\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let restored = @oci.Image::read(v1)
  assert_eq(restored.name, "alpine")
  assert_eq(restored.tag, "3.24")
  assert_eq(restored.arch, "arm64")
  assert_true(restored.aot_cache.is_empty())
  assert_eq(restored.save()[4], b'\x02')
}
