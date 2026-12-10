///|
test "bench crc32 2MiB" (b : @bench.T) {
  let buf = Bytes::make(2 * 1024 * 1024, b'\x00')
  b.bench(fn() { b.keep(@offload.crc32(buf)) })
}
