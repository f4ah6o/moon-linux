///|
test "network zero-trust policy blocks external hosts by default" {
  let net = @net.Network::new()
  let blocked = try {
    let _ = net.resolve("example.com", policy=@net.NetPolicy::Isolated)
    false
  } catch {
    @net.NetError::BlockedByPolicy(_) => true
    _ => false
  }
  assert_true(blocked)
  let ip = net.resolve(
    "example.com",
    policy=@net.NetPolicy::AllowHosts(["example.com"]),
  )
  assert_eq(ip, "198.18.0.1")
}

///|
test "network service discovery and in-process dial" {
  let net = @net.Network::new()
  let _ = net.register("db", aliases=["postgres"])
  net.listen("db", 5432, fn(req) { b"PONG:" + req })
  let res = net.dial("postgres", 5432, b"SELECT 1")
  assert_eq(res, b"PONG:SELECT 1")
}
