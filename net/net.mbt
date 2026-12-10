///|
/// Virtual network switch, zero-trust DNS/egress policy, and in-process service routing.

///|
#derive(Debug, Eq)
pub suberror NetError {
  BlockedByPolicy(String)
  ConnectionRefused(String, Int32)
  PortAlreadyBound(String, Int32)
}

///|
#derive(Debug, Eq)
pub(all) enum NetPolicy {
  Isolated
  AllowHosts(Array[String])
  AllowAll
}

///|
pub fn NetPolicy::allows(self : NetPolicy, host : String) -> Bool {
  match self {
    NetPolicy::Isolated => false
    NetPolicy::AllowAll => true
    NetPolicy::AllowHosts(allowed) => {
      for h in allowed {
        if h == host {
          return true
        }
      }
      false
    }
  }
}

///|
#derive(Debug, Eq)
pub struct PortForward {
  proto : String
  host_addr : String
  guest_port : Int32
}

///|
/// In-process virtual network switch allowing machines and host services to communicate by name.
pub struct Network {
  dns_table : Map[String, String]
  listeners : Map[String, (Bytes) -> Bytes]
  forwards : Array[PortForward]
  mut next_ip_octet : Int32
}

///|
pub fn Network::new() -> Network {
  { dns_table: {}, listeners: {}, forwards: [], next_ip_octet: 2, }
}

///|
/// Register a machine or host service name (and optional aliases) on the virtual switch.
pub fn Network::register(
  self : Network,
  name : String,
  aliases~ : Array[String] = [],
) -> String {
  let ip = "10.88.0." + self.next_ip_octet.to_string()
  self.next_ip_octet = self.next_ip_octet + 1
  self.dns_table[name] = ip
  for a in aliases {
    self.dns_table[a] = ip
  }
  ip
}

///|
pub fn Network::resolve(
  self : Network,
  name : String,
  policy~ : NetPolicy = NetPolicy::Isolated,
) -> String raise NetError {
  match self.dns_table.get(name) {
    Some(ip) => ip
    None =>
      if policy.allows(name) {
        // Placeholder address in 198.18.0.0/15 for policy-allowed external hosts
        "198.18.0.1"
      } else {
        raise NetError::BlockedByPolicy(name)
      }
  }
}

///|
fn endpoint_key(host_or_ip : String, port : Int32) -> String {
  host_or_ip + ":" + port.to_string()
}

///|
pub fn Network::listen(
  self : Network,
  name : String,
  port : Int32,
  handler : (Bytes) -> Bytes,
) -> Unit raise NetError {
  let ip = match self.dns_table.get(name) {
    Some(existing) => existing
    None => self.register(name)
  }
  let key = endpoint_key(ip, port)
  if self.listeners.contains(key) {
    raise NetError::PortAlreadyBound(name, port)
  }
  self.listeners[key] = handler
}

///|
pub fn Network::dial(
  self : Network,
  name : String,
  port : Int32,
  payload : Bytes,
  policy~ : NetPolicy = NetPolicy::Isolated,
) -> Bytes raise NetError {
  let ip = self.resolve(name, policy~)
  let key = endpoint_key(ip, port)
  match self.listeners.get(key) {
    Some(handler) => handler(payload)
    None => raise NetError::ConnectionRefused(name, port)
  }
}

///|
pub fn Network::publish(
  self : Network,
  proto : String,
  host_addr : String,
  guest_port : Int32,
) -> PortForward {
  let fwd : PortForward = { proto, host_addr, guest_port, }
  self.forwards.push(fwd)
  fwd
}
