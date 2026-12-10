///|
/// OCI image manifest validation (`linux/arm64`), layer assembly, and single-binary
/// serialization (`save` / `read`) for embedding containers in MoonBit binaries.

///|
#derive(Debug, Eq)
pub suberror OciError {
  UnsupportedPlatform(String)
  InvalidArchive(String)
}

///|
#derive(Debug, Eq)
pub(all) struct ImageLayer {
  files : Array[(String, Bytes)]
  whiteouts : Array[String]
}

///|
#derive(Debug, Eq)
pub(all) struct Image {
  name : String
  tag : String
  arch : String
  entrypoint : Array[String]
  env : Array[String]
  layers : Array[ImageLayer]
}

///|
pub fn Image::validate_platform(self : Image) -> Unit raise OciError {
  if self.arch != "arm64" && self.arch != "aarch64" {
    raise OciError::UnsupportedPlatform(self.arch)
  }
}

///|
/// Materializes all OCI layers into a read-only lower `MemFs`, applying whiteouts.
pub fn Image::build_rootfs(self : Image) -> @fs.MemFs raise OciError {
  self.validate_platform()
  let rootfs = @fs.MemFs::new()
  for layer in self.layers {
    for wh in layer.whiteouts {
      if rootfs.exists(wh) {
        rootfs.remove(wh) catch {
          _ => ()
        }
      }
    }
    for entry in layer.files {
      let (path, data) = entry
      rootfs.write_file(path, data, mode=0o755) catch {
        _ => ()
      }
    }
  }
  rootfs
}

///|
fn write_str(out : Array[Byte], s : String) -> Unit {
  let bytes = @utf8.encode(s)
  let len_buf = FixedArray::make(4, b'\x00')
  @shm.write_u32_le(len_buf, 0, bytes.length().reinterpret_as_uint())
  for i = 0; i < 4; i = i + 1 {
    out.push(len_buf[i])
  }
  for i = 0; i < bytes.length(); i = i + 1 {
    out.push(bytes[i])
  }
}

///|
fn write_bytes_blob(out : Array[Byte], b : Bytes) -> Unit {
  let len_buf = FixedArray::make(4, b'\x00')
  @shm.write_u32_le(len_buf, 0, b.length().reinterpret_as_uint())
  for i = 0; i < 4; i = i + 1 {
    out.push(len_buf[i])
  }
  for i = 0; i < b.length(); i = i + 1 {
    out.push(b[i])
  }
}

///|
fn read_u32_at(data : Bytes, pos : Ref[Int32]) -> Int32 raise OciError {
  if pos.val + 4 > data.length() {
    raise OciError::InvalidArchive("unexpected EOF reading u32")
  }
  let v = @shm.read_u32_le(data, pos.val).reinterpret_as_int()
  pos.val = pos.val + 4
  v
}

///|
fn read_bytes_at(data : Bytes, pos : Ref[Int32]) -> Bytes raise OciError {
  let len = read_u32_at(data, pos)
  if len < 0 || pos.val + len > data.length() {
    raise OciError::InvalidArchive("unexpected EOF reading blob")
  }
  let buf = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    buf[i] = data[pos.val + i]
  }
  pos.val = pos.val + len
  Bytes::from_array(buf)
}

///|
fn read_str_at(data : Bytes, pos : Ref[Int32]) -> String raise OciError {
  let b = read_bytes_at(data, pos)
  @utf8.decode(b) catch {
    _ => raise OciError::InvalidArchive("invalid utf8 string")
  }
}

///|
/// Serializes a validated OCI image into a single `.mimg` blob for embedding.
pub fn Image::save(self : Image) -> Bytes raise OciError {
  self.validate_platform()
  let out : Array[Byte] = [
    b'M', b'O', b'C', b'I', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  write_str(out, self.name)
  write_str(out, self.tag)
  write_str(out, self.arch)
  write_str(out, self.entrypoint.join("\u{0000}"))
  write_str(out, self.env.join("\u{0000}"))
  let lc = FixedArray::make(4, b'\x00')
  @shm.write_u32_le(lc, 0, self.layers.length().reinterpret_as_uint())
  for i = 0; i < 4; i = i + 1 {
    out.push(lc[i])
  }
  for layer in self.layers {
    let fc = FixedArray::make(4, b'\x00')
    @shm.write_u32_le(fc, 0, layer.files.length().reinterpret_as_uint())
    for i = 0; i < 4; i = i + 1 {
      out.push(fc[i])
    }
    for entry in layer.files {
      write_str(out, entry.0)
      write_bytes_blob(out, entry.1)
    }
    let wc = FixedArray::make(4, b'\x00')
    @shm.write_u32_le(wc, 0, layer.whiteouts.length().reinterpret_as_uint())
    for i = 0; i < 4; i = i + 1 {
      out.push(wc[i])
    }
    for w in layer.whiteouts {
      write_str(out, w)
    }
  }
  Bytes::from_array(out)
}

///|
fn split_nul(s : String) -> Array[String] {
  if s == "" {
    return []
  }
  let out : Array[String] = []
  for part in s.split("\u{0000}") {
    out.push(part.to_owned())
  }
  out
}

///|
/// Deserializes an embedded `.mimg` blob back into an `Image`.
pub fn Image::read(data : Bytes) -> Image raise OciError {
  if data.length() < 8 ||
    data[0] != b'M' ||
    data[1] != b'O' ||
    data[2] != b'C' ||
    data[3] != b'I' {
    raise OciError::InvalidArchive("invalid MOCI magic")
  }
  let pos : Ref[Int32] = { val: 8, }
  let name = read_str_at(data, pos)
  let tag = read_str_at(data, pos)
  let arch = read_str_at(data, pos)
  let entrypoint = split_nul(read_str_at(data, pos))
  let env = split_nul(read_str_at(data, pos))
  let layer_count = read_u32_at(data, pos)
  let layers : Array[ImageLayer] = []
  for _i = 0; _i < layer_count; _i = _i + 1 {
    let file_count = read_u32_at(data, pos)
    let files : Array[(String, Bytes)] = []
    for _j = 0; _j < file_count; _j = _j + 1 {
      let path = read_str_at(data, pos)
      let blob = read_bytes_at(data, pos)
      files.push((path, blob))
    }
    let wh_count = read_u32_at(data, pos)
    let whiteouts : Array[String] = []
    for _k = 0; _k < wh_count; _k = _k + 1 {
      whiteouts.push(read_str_at(data, pos))
    }
    layers.push({ files, whiteouts, })
  }
  let img : Image = { name, tag, arch, entrypoint, env, layers, }
  img.validate_platform()
  img
}
