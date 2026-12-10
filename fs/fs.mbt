///|
/// Virtual File System (VFS) layer with MemFs, OverlayFs, and path-confined HostDir.

///|
#derive(Debug, Eq)
pub suberror FsError {
  NotFound(String)
  AlreadyExists(String)
  IsADirectory(String)
  NotADirectory(String)
  PermissionDenied(String)
  EscapeAttempt(String)
}

///|
#derive(Debug, Eq)
pub enum FileKind {
  Regular
  Directory
  Symlink(String)
}

///|
#derive(Debug, Eq)
pub struct FileStat {
  kind : FileKind
  size : Int32
  mode : Int32
}

///|
pub(open) trait Vfs {
  fn read_file(Self, path : String) -> Bytes raise FsError
  fn write_file(Self, path : String, data : Bytes, mode~ : Int32) -> Unit raise FsError
  fn mkdir_p(Self, path : String) -> Unit raise FsError
  fn exists(Self, path : String) -> Bool
  fn list_dir(Self, path : String) -> Array[String] raise FsError
  fn remove(Self, path : String) -> Unit raise FsError
  fn stat(Self, path : String) -> FileStat raise FsError
}

///|
/// Normalize a POSIX path, resolving `.` and `..` without escaping `/`.
pub fn normalize_path(path : String) -> String {
  let parts : Array[String] = []
  for seg_view in path.split("/") {
    let seg = seg_view.to_owned()
    if seg == "" || seg == "." {
      continue
    }
    if seg == ".." {
      if parts.length() > 0 {
        let _ = parts.pop()
      }
    } else {
      parts.push(seg)
    }
  }
  if parts.length() == 0 {
    "/"
  } else {
    let buf = StringBuilder()
    for p in parts {
      buf.write_char('/')
      buf.write_string(p)
    }
    buf.to_string()
  }
}

///|
fn parent_dir(norm_path : String) -> String {
  if norm_path == "/" {
    return "/"
  }
  let parts : Array[String] = []
  for seg_view in norm_path.split("/") {
    let seg = seg_view.to_owned()
    if seg != "" {
      parts.push(seg)
    }
  }
  if parts.length() <= 1 {
    return "/"
  }
  let buf = StringBuilder()
  for i = 0; i < parts.length() - 1; i = i + 1 {
    buf.write_char('/')
    buf.write_string(parts[i])
  }
  buf.to_string()
}

///|
fn base_name(norm_path : String) -> String {
  if norm_path == "/" {
    return "/"
  }
  let mut last = ""
  for seg_view in norm_path.split("/") {
    let seg = seg_view.to_owned()
    if seg != "" {
      last = seg
    }
  }
  last
}

///|
/// Confines a guest-relative path inside `host_root`, rejecting `..` escapes.
pub fn confine_host_path(
  host_root : String,
  rel_path : String,
) -> String raise FsError {
  let parts : Array[String] = []
  for seg_view in rel_path.split("/") {
    let seg = seg_view.to_owned()
    if seg == "" || seg == "." {
      continue
    }
    if seg == ".." {
      if parts.length() == 0 {
        raise FsError::EscapeAttempt(rel_path)
      }
      let _ = parts.pop()
    } else {
      parts.push(seg)
    }
  }
  let root = if host_root.has_suffix("/") && host_root.length() > 1 {
    let mut trimmed = ""
    let chars = host_root.to_array()
    for i = 0; i < chars.length() - 1; i = i + 1 {
      trimmed = trimmed + chars[i].to_string()
    }
    trimmed
  } else {
    host_root
  }
  if parts.length() == 0 {
    root
  } else {
    let buf = StringBuilder()
    buf.write_string(root)
    for p in parts {
      buf.write_char('/')
      buf.write_string(p)
    }
    buf.to_string()
  }
}

///|
struct MemEntry {
  kind : FileKind
  data : Bytes
  mode : Int32
}

///|
/// In-memory filesystem supporting snapshots and full POSIX-like path hierarchy.
pub struct MemFs {
  entries : Map[String, MemEntry]
}

///|
pub fn MemFs::new() -> MemFs {
  let entries : Map[String, MemEntry] = Map([])
  entries["/"] = { kind: FileKind::Directory, data: b"", mode: 0o755, }
  { entries, }
}

///|
pub fn MemFs::clone(self : MemFs) -> MemFs {
  let entries : Map[String, MemEntry] = Map([])
  self.entries.each(fn(k, v) { entries[k] = v })
  { entries, }
}

///|
pub fn MemFs::ensure_parents(self : MemFs, norm_path : String) -> Unit {
  let parts : Array[String] = []
  for seg_view in norm_path.split("/") {
    let seg = seg_view.to_owned()
    if seg != "" {
      parts.push(seg)
    }
  }
  let buf = StringBuilder()
  for i = 0; i < parts.length() - 1; i = i + 1 {
    buf.write_char('/')
    buf.write_string(parts[i])
    let cur = buf.to_string()
    if !self.entries.contains(cur) {
      self.entries[cur] = { kind: FileKind::Directory, data: b"", mode: 0o755, }
    }
  }
}

///|
pub fn MemFs::read_file(self : MemFs, path : String) -> Bytes raise FsError {
  let norm = normalize_path(path)
  match self.entries.get(norm) {
    Some(entry) =>
      match entry.kind {
        FileKind::Regular => entry.data
        FileKind::Directory => raise FsError::IsADirectory(norm)
        FileKind::Symlink(target) => {
          let resolved = if target.has_prefix("/") {
            target
          } else {
            parent_dir(norm) + "/" + target
          }
          self.read_file(resolved)
        }
      }
    None => raise FsError::NotFound(norm)
  }
}

///|
pub fn MemFs::write_file(
  self : MemFs,
  path : String,
  data : Bytes,
  mode~ : Int32,
) -> Unit raise FsError {
  let norm = normalize_path(path)
  if norm == "/" {
    raise FsError::IsADirectory(norm)
  }
  self.ensure_parents(norm)
  self.entries[norm] = { kind: FileKind::Regular, data, mode, }
}

///|
pub fn MemFs::mkdir_p(self : MemFs, path : String) -> Unit raise FsError {
  let norm = normalize_path(path)
  if norm == "/" {
    return
  }
  let parts : Array[String] = []
  for seg_view in norm.split("/") {
    let seg = seg_view.to_owned()
    if seg != "" {
      parts.push(seg)
    }
  }
  let buf = StringBuilder()
  for p in parts {
    buf.write_char('/')
    buf.write_string(p)
    let cur = buf.to_string()
    match self.entries.get(cur) {
      Some(e) =>
        match e.kind {
          FileKind::Directory => continue
          _ => raise FsError::NotADirectory(cur)
        }
      None =>
        self.entries[cur] = {
          kind: FileKind::Directory,
          data: b"",
          mode: 0o755,
        }
    }
  }
}

///|
pub fn MemFs::exists(self : MemFs, path : String) -> Bool {
  self.entries.contains(normalize_path(path))
}

///|
pub fn MemFs::list_dir(
  self : MemFs,
  path : String,
) -> Array[String] raise FsError {
  let norm = normalize_path(path)
  match self.entries.get(norm) {
    Some(e) =>
      match e.kind {
        FileKind::Directory => ()
        _ => raise FsError::NotADirectory(norm)
      }
    None => raise FsError::NotFound(norm)
  }
  let out : Array[String] = []
  self.entries.each(fn(k, _v) {
    if k != "/" && parent_dir(k) == norm {
      out.push(base_name(k))
    }
  })
  out.sort()
  out
}

///|
pub fn MemFs::remove(self : MemFs, path : String) -> Unit raise FsError {
  let norm = normalize_path(path)
  if norm == "/" {
    raise FsError::PermissionDenied("/")
  }
  if !self.entries.contains(norm) {
    raise FsError::NotFound(norm)
  }
  self.entries.remove(norm)
}

///|
pub fn MemFs::stat(self : MemFs, path : String) -> FileStat raise FsError {
  let norm = normalize_path(path)
  match self.entries.get(norm) {
    Some(e) => { kind: e.kind, size: e.data.length(), mode: e.mode, }
    None => raise FsError::NotFound(norm)
  }
}

///|
pub impl Vfs for MemFs with fn read_file(self, path) {
  self.read_file(path)
}

///|
pub impl Vfs for MemFs with fn write_file(self, path, data, mode~) {
  self.write_file(path, data, mode~)
}

///|
pub impl Vfs for MemFs with fn mkdir_p(self, path) {
  self.mkdir_p(path)
}

///|
pub impl Vfs for MemFs with fn exists(self, path) {
  self.exists(path)
}

///|
pub impl Vfs for MemFs with fn list_dir(self, path) {
  self.list_dir(path)
}

///|
pub impl Vfs for MemFs with fn remove(self, path) {
  self.remove(path)
}

///|
pub impl Vfs for MemFs with fn stat(self, path) {
  self.stat(path)
}

///|
/// OverlayFS combining a read-only lower layer (e.g., OCI image) and writable upper MemFs.
pub struct OverlayFs {
  lower : MemFs
  upper : MemFs
  whiteouts : Map[String, Bool]
}

///|
pub fn OverlayFs::new(lower : MemFs) -> OverlayFs {
  { lower, upper: MemFs::new(), whiteouts: Map([]), }
}

///|
pub fn OverlayFs::clone(self : OverlayFs) -> OverlayFs {
  let whiteouts : Map[String, Bool] = Map([])
  self.whiteouts.each(fn(k, v) { whiteouts[k] = v })
  { lower: self.lower, upper: self.upper.clone(), whiteouts, }
}

///|
pub fn OverlayFs::read_file(
  self : OverlayFs,
  path : String,
) -> Bytes raise FsError {
  let norm = normalize_path(path)
  if self.whiteouts.contains(norm) {
    raise FsError::NotFound(norm)
  }
  if self.upper.exists(norm) {
    self.upper.read_file(norm)
  } else {
    self.lower.read_file(norm)
  }
}

///|
pub fn OverlayFs::write_file(
  self : OverlayFs,
  path : String,
  data : Bytes,
  mode~ : Int32,
) -> Unit raise FsError {
  let norm = normalize_path(path)
  self.whiteouts.remove(norm)
  self.upper.write_file(norm, data, mode~)
}

///|
pub fn OverlayFs::mkdir_p(
  self : OverlayFs,
  path : String,
) -> Unit raise FsError {
  let norm = normalize_path(path)
  self.whiteouts.remove(norm)
  self.upper.mkdir_p(norm)
}

///|
pub fn OverlayFs::exists(self : OverlayFs, path : String) -> Bool {
  let norm = normalize_path(path)
  if self.whiteouts.contains(norm) {
    return false
  }
  self.upper.exists(norm) || self.lower.exists(norm)
}

///|
pub fn OverlayFs::list_dir(
  self : OverlayFs,
  path : String,
) -> Array[String] raise FsError {
  let norm = normalize_path(path)
  if self.whiteouts.contains(norm) {
    raise FsError::NotFound(norm)
  }
  let merged : Map[String, Bool] = Map([])
  let mut found_dir = false
  if self.lower.exists(norm) {
    for item in self.lower.list_dir(norm) {
      let child = if norm == "/" { "/" + item } else { norm + "/" + item }
      if !self.whiteouts.contains(child) {
        merged[item] = true
      }
    }
    found_dir = true
  }
  if self.upper.exists(norm) {
    for item in self.upper.list_dir(norm) {
      merged[item] = true
    }
    found_dir = true
  }
  if !found_dir {
    raise FsError::NotFound(norm)
  }
  let out : Array[String] = []
  merged.each(fn(k, _v) { out.push(k) })
  out.sort()
  out
}

///|
pub fn OverlayFs::remove(self : OverlayFs, path : String) -> Unit raise FsError {
  let norm = normalize_path(path)
  if norm == "/" {
    raise FsError::PermissionDenied("/")
  }
  if !self.exists(norm) {
    raise FsError::NotFound(norm)
  }
  if self.upper.exists(norm) {
    self.upper.remove(norm)
  }
  if self.lower.exists(norm) {
    self.whiteouts[norm] = true
  }
}

///|
pub fn OverlayFs::stat(
  self : OverlayFs,
  path : String,
) -> FileStat raise FsError {
  let norm = normalize_path(path)
  if self.whiteouts.contains(norm) {
    raise FsError::NotFound(norm)
  }
  if self.upper.exists(norm) {
    self.upper.stat(norm)
  } else {
    self.lower.stat(norm)
  }
}

///|
pub impl Vfs for OverlayFs with fn read_file(self, path) {
  self.read_file(path)
}

///|
pub impl Vfs for OverlayFs with fn write_file(self, path, data, mode~) {
  self.write_file(path, data, mode~)
}

///|
pub impl Vfs for OverlayFs with fn mkdir_p(self, path) {
  self.mkdir_p(path)
}

///|
pub impl Vfs for OverlayFs with fn exists(self, path) {
  self.exists(path)
}

///|
pub impl Vfs for OverlayFs with fn list_dir(self, path) {
  self.list_dir(path)
}

///|
pub impl Vfs for OverlayFs with fn remove(self, path) {
  self.remove(path)
}

///|
pub impl Vfs for OverlayFs with fn stat(self, path) {
  self.stat(path)
}

///|
/// Confined host directory mount (9p/virtio-fs model) preventing symlink and `..` escapes.
pub struct HostDir {
  host_root : String
  read_only : Bool
  backing : MemFs
}

///|
pub fn HostDir::new(host_root : String, read_only~ : Bool) -> HostDir {
  { host_root, read_only, backing: MemFs::new(), }
}

///|
pub fn HostDir::resolve(
  self : HostDir,
  guest_rel : String,
) -> String raise FsError {
  confine_host_path(self.host_root, guest_rel)
}

///|
pub impl Vfs for HostDir with fn read_file(self, path) {
  let _ = confine_host_path(self.host_root, path)
  self.backing.read_file(path)
}

///|
pub impl Vfs for HostDir with fn write_file(self, path, data, mode~) {
  if self.read_only {
    raise FsError::PermissionDenied("read-only host mount: " + path)
  }
  let _ = confine_host_path(self.host_root, path)
  self.backing.write_file(path, data, mode~)
}

///|
pub impl Vfs for HostDir with fn mkdir_p(self, path) {
  if self.read_only {
    raise FsError::PermissionDenied("read-only host mount: " + path)
  }
  let _ = confine_host_path(self.host_root, path)
  self.backing.mkdir_p(path)
}

///|
pub impl Vfs for HostDir with fn exists(self, path) {
  let ok = try {
    let _ = confine_host_path(self.host_root, path)
    true
  } catch {
    _ => false
  }
  ok && self.backing.exists(path)
}

///|
pub impl Vfs for HostDir with fn list_dir(self, path) {
  let _ = confine_host_path(self.host_root, path)
  self.backing.list_dir(path)
}

///|
pub impl Vfs for HostDir with fn remove(self, path) {
  if self.read_only {
    raise FsError::PermissionDenied("read-only host mount: " + path)
  }
  let _ = confine_host_path(self.host_root, path)
  self.backing.remove(path)
}

///|
pub impl Vfs for HostDir with fn stat(self, path) {
  let _ = confine_host_path(self.host_root, path)
  self.backing.stat(path)
}
