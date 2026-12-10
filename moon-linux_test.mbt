///|
test "end-to-end multi-machine network and hybrid execution" {
  let net = @moon-linux.new_network()
  net.listen("api", 8080, fn(req) { b"HTTP/1.1 200 OK\n\n" + req })
  let img : @oci.Image = {
    name: "alpine",
    tag: "3.24",
    arch: "arm64",
    entrypoint: ["/bin/sh"],
    env: [],
    aot_cache: [],
    layers: [
      {
        files: [("/usr/bin/edge-worker.wasm", b"\x00asm\x01\x00\x00\x00")],
        whiteouts: [],
      },
    ],
  }
  let blob = img.save()
  let loaded = @moon-linux.read_image(blob)
  let cfg : @vm.Config = {
    ..@moon-linux.default_config(),
    image: Some(loaded),
    memory_bytes: 16384,
    network: Some(net),
    network_name: "app",
    wasm_bins: [
      (
        "/usr/bin/edge-worker.wasm",
        fn(_bin, _ctx) { { exit_code: 0, stdout: b"fast-wasm", stderr: b"", } },
      ),
    ],
  }
  @moon-linux.with_machine(cfg, fn(m) raise {
    let out = m.exec("/usr/bin/edge-worker.wasm")
    assert_true(@moon-linux.is_direct_wasm(out))
    assert_eq(out.stdout, b"fast-wasm")
    let resp = m.dial("api", 8080, b"GET /health")
    assert_eq(resp, b"HTTP/1.1 200 OK\n\nGET /health")
  })
}
