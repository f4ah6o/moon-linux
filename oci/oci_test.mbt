///|
test "oci rejects non-arm64 images" {
  let amd64 : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "amd64",
    entrypoint: ["/bin/sh"],
    env: [],
    layers: [],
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
test "oci save and read roundtrip with rootfs layers" {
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
  }
  let blob = img.save()
  let restored = @oci.Image::read(blob)
  assert_eq(restored, img)
  let rootfs = restored.build_rootfs()
  assert_eq(rootfs.read_file("/etc/alpine-release"), b"3.24.0\n")
  assert_false(rootfs.exists("/tmp/drop"))
}
