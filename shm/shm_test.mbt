///|
test "shm frame encode and decode roundtrip" {
  let payload = b"hello kwshm"
  let frame = @shm.ShmFrame::new(0x0102, 0x0001, 42U, payload)
  let encoded = frame.encode()
  let decoded = @shm.ShmFrame::decode(encoded)
  assert_eq(decoded, frame)
}

///|
test "shm region read write and snapshot restore" {
  let region = @shm.ShmRegion::new(64)
  region.write_at(8, b"moon-linux")
  assert_eq(region.read_at(8, 10), b"moon-linux")
  let snap = region.snapshot()
  region.write_at(8, b"overwritten")
  assert_eq(region.read_at(8, 11), b"overwritten")
  region.restore(snap)
  assert_eq(region.read_at(8, 10), b"moon-linux")
}
