///|
/// Pure MoonBit `duckdb.mbt/engine` bridge for `moon-linux` demos.
/// Compiles cleanly to both `--target js` (AF_VSOCK host accelerator)
/// and `--target wasm` (binfmt_wasm / direct WebAssembly.Module execution).
fn json_escape(s : String) -> String {
  Json::string(s).stringify()
}

///|
fn scalar_text(v : @engine.Scalar) -> String {
  match v {
    @engine.Scalar::Null => "NULL"
    _ => v.to_duckdb_string()
  }
}

///|
fn collect_rows(out : @engine.QueryOutput) -> Array[Array[String]] {
  let rows : Array[Array[String]] = []
  let col_count = out.names.length()
  for chunk in out.chunks {
    for r = 0; r < chunk.row_count; r = r + 1 {
      let row : Array[String] = []
      for c = 0; c < col_count; c = c + 1 {
        row.push(scalar_text(chunk.columns[c].value_at(r)))
      }
      rows.push(row)
    }
  }
  rows
}

///|
fn exec_multi(
  db : @engine.Database,
  sql : String,
) -> Result[@engine.QueryOutput, String] {
  if sql.trim().is_empty() {
    return Ok(@engine.QueryOutput::empty())
  }
  match db.execute(sql) {
    Ok(out) => Ok(out)
    Err(e) => Err(e.message())
  }
}

///|
fn format_output_json(out : @engine.QueryOutput) -> String {
  let rows = collect_rows(out)
  let buf = StringBuilder()
  buf.write_string("{\"ok\":true,\"columns\":[")
  for i = 0; i < out.names.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(json_escape(out.names[i]))
  }
  buf.write_string("],\"types\":[")
  for i = 0; i < out.types.length(); i = i + 1 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(json_escape(out.types[i].sql_name()))
  }
  buf.write_string("],\"row_count\":")
  buf.write_string(rows.length().to_string())
  buf.write_string(",\"rows\":[")
  for r = 0; r < rows.length(); r = r + 1 {
    if r > 0 {
      buf.write_char(',')
    }
    buf.write_char('[')
    let row = rows[r]
    for c = 0; c < row.length(); c = c + 1 {
      if c > 0 {
        buf.write_char(',')
      }
      buf.write_string(json_escape(row[c]))
    }
    buf.write_char(']')
  }
  buf.write_string("]}")
  buf.to_string()
}

///|
fn pad_right(s : String, width : Int32) -> String {
  let buf = StringBuilder()
  buf.write_string(s)
  let mut rem = width - s.length()
  while rem > 0 {
    buf.write_char(' ')
    rem = rem - 1
  }
  buf.to_string()
}

///|
fn repeat_char(ch : Char, count : Int32) -> String {
  let buf = StringBuilder()
  for _i = 0; _i < count; _i = _i + 1 {
    buf.write_char(ch)
  }
  buf.to_string()
}

///|
fn format_output_table(out : @engine.QueryOutput) -> String {
  if out.names.is_empty() {
    return "(0 rows)"
  }
  let rows = collect_rows(out)
  let cols = out.names.length()
  let widths : Array[Int32] = []
  for c = 0; c < cols; c = c + 1 {
    let mut w = out.names[c].length()
    for r = 0; r < rows.length(); r = r + 1 {
      let cell_len = rows[r][c].length()
      if cell_len > w {
        w = cell_len
      }
    }
    if w > 48 {
      w = 48
    }
    widths.push(w)
  }
  let buf = StringBuilder()
  for c = 0; c < cols; c = c + 1 {
    if c > 0 {
      buf.write_string(" | ")
    }
    buf.write_string(pad_right(out.names[c], widths[c]))
  }
  buf.write_char('\n')
  for c = 0; c < cols; c = c + 1 {
    if c > 0 {
      buf.write_string("-+-")
    }
    buf.write_string(repeat_char('-', widths[c]))
  }
  buf.write_char('\n')
  for r = 0; r < rows.length(); r = r + 1 {
    for c = 0; c < cols; c = c + 1 {
      if c > 0 {
        buf.write_string(" | ")
      }
      buf.write_string(pad_right(rows[r][c], widths[c]))
    }
    buf.write_char('\n')
  }
  buf.write_string("(")
  buf.write_string(rows.length().to_string())
  buf.write_string(" rows)")
  buf.to_string()
}

///|
fn format_output_tsv(out : @engine.QueryOutput) -> String {
  let rows = collect_rows(out)
  let buf = StringBuilder()
  for r = 0; r < rows.length(); r = r + 1 {
    if r > 0 {
      buf.write_char('\n')
    }
    let row = rows[r]
    for c = 0; c < row.length(); c = c + 1 {
      if c > 0 {
        buf.write_char('\t')
      }
      buf.write_string(row[c])
    }
  }
  buf.to_string()
}

///|
fn run_query(
  setup_sql : String,
  query_sql : String,
) -> Result[@engine.QueryOutput, String] {
  let db = @engine.Database::new()
  if !setup_sql.trim().is_empty() {
    match exec_multi(db, setup_sql) {
      Ok(_) => ()
      Err(msg) => return Err(msg)
    }
  }
  exec_multi(db, query_sql)
}

///|
/// Execute SQL and return JSON: { ok, columns, types, rows, row_count } or { ok: false, error }.
pub fn sql_exec_json(setup_sql : String, query_sql : String) -> String {
  match run_query(setup_sql, query_sql) {
    Err(msg) => "{\"ok\":false,\"error\":" + json_escape(msg) + "}"
    Ok(out) => format_output_json(out)
  }
}

///|
/// Execute SQL and return an ASCII box table for terminal stdout.
pub fn sql_exec_table(setup_sql : String, query_sql : String) -> String {
  match run_query(setup_sql, query_sql) {
    Err(msg) => "ERROR: " + msg
    Ok(out) => format_output_table(out)
  }
}

///|
/// Execute SQL and return raw TSV (no header) for piping into `sh`, `awk`, etc.
pub fn sql_exec_tsv(setup_sql : String, query_sql : String) -> String {
  match run_query(setup_sql, query_sql) {
    Err(msg) => "ERROR: " + msg
    Ok(out) => format_output_tsv(out)
  }
}

///|
fn split_by(s : String, sep : Char) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
    if ch == sep {
      out.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn parse_i64_or_zero(s : String) -> (Int64, Bool) {
  let trimmed = s.trim()
  if trimmed.is_empty() {
    return (0L, false)
  }
  let mut neg = false
  let mut started = false
  let mut acc : Int64 = 0L
  for ch in trimmed {
    if !started && ch == '-' {
      neg = true
      started = true
    } else if !started && ch == '+' {
      started = true
    } else if ch >= '0' && ch <= '9' {
      started = true
      acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    } else {
      return (0L, false)
    }
  }
  if !started {
    (0L, false)
  } else {
    (if neg { -acc } else { acc }, true)
  }
}

///|
fn load_tsv_table(
  db : @engine.Database,
  table_name : String,
  headers_tsv : String,
  types_tsv : String,
  rows_tsv : String,
) -> Result[Int32, String] {
  let headers = split_by(headers_tsv, '\t')
  let types_raw = split_by(types_tsv, '\t')
  let col_count = headers.length()
  if col_count == 0 || headers[0].is_empty() {
    return Err("empty headers")
  }
  let logical_types : Array[@engine.LogicalType] = []
  let ddl = StringBuilder()
  ddl.write_string("CREATE TABLE ")
  ddl.write_string(table_name)
  ddl.write_string(" (")
  for c = 0; c < col_count; c = c + 1 {
    if c > 0 {
      ddl.write_string(", ")
    }
    ddl.write_char('"')
    ddl.write_string(headers[c])
    ddl.write_char('"')
    let t = if c < types_raw.length() { types_raw[c] } else { "VARCHAR" }
    if t == "BIGINT" {
      ddl.write_string(" BIGINT")
      logical_types.push(@engine.LogicalType::BigInt)
    } else {
      ddl.write_string(" VARCHAR")
      logical_types.push(@engine.LogicalType::Varchar)
    }
  }
  ddl.write_char(')')
  match exec_multi(db, ddl.to_string()) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  if rows_tsv.is_empty() {
    return Ok(0)
  }
  let lines = split_by(rows_tsv, '\n')
  let parsed : Array[Array[String]] = []
  for line in lines {
    if !line.is_empty() {
      parsed.push(split_by(line, '\t'))
    }
  }
  let n_rows = parsed.length()
  if n_rows == 0 {
    return Ok(0)
  }
  let columns : Array[@engine.Column] = []
  for c = 0; c < col_count; c = c + 1 {
    match logical_types[c] {
      @engine.LogicalType::BigInt => {
        let arr = FixedArray::make(n_rows, 0L)
        let validity = @engine.ValidityBitmap::new(n_rows, true)
        for r = 0; r < n_rows; r = r + 1 {
          let row = parsed[r]
          let cell = if c < row.length() { row[c] } else { "" }
          let (v, ok) = parse_i64_or_zero(cell)
          arr[r] = v
          if !ok {
            validity.set(r, false)
          }
        }
        columns.push(
          @engine.Column::from_data_with_validity(
            @engine.LogicalType::BigInt,
            @engine.ColumnData::Int64(arr),
            validity,
          ),
        )
      }
      _ => {
        let arr : Array[String] = Array::make(n_rows, "")
        for r = 0; r < n_rows; r = r + 1 {
          let row = parsed[r]
          arr[r] = if c < row.length() { row[c] } else { "" }
        }
        columns.push(
          @engine.Column::from_data(
            @engine.LogicalType::Varchar,
            @engine.ColumnData::Varchar(arr),
          ),
        )
      }
    }
  }
  let chunk = match @engine.Chunk::make(logical_types, columns) {
    Ok(ch) => ch
    Err(e) => return Err(e)
  }
  db.append_chunk(table_name, headers, chunk)
}

///|
/// High-speed tabular loader (via `append_chunk`) + SQL query runner.
/// `fmt`: "json", "tsv", or "table"
pub fn sql_query_tsv(
  table_name : String,
  headers_tsv : String,
  types_tsv : String,
  rows_tsv : String,
  extra_setup_sql : String,
  query_sql : String,
  fmt : String,
) -> String {
  let db = @engine.Database::new()
  if !extra_setup_sql.trim().is_empty() {
    match exec_multi(db, extra_setup_sql) {
      Ok(_) => ()
      Err(msg) =>
        return if fmt == "json" {
          "{\"ok\":false,\"error\":" + json_escape(msg) + "}"
        } else {
          "ERROR: " + msg
        }
    }
  }
  if !headers_tsv.is_empty() {
    match load_tsv_table(db, table_name, headers_tsv, types_tsv, rows_tsv) {
      Ok(_) => ()
      Err(msg) =>
        return if fmt == "json" {
          "{\"ok\":false,\"error\":" + json_escape(msg) + "}"
        } else {
          "ERROR: " + msg
        }
    }
  }
  match exec_multi(db, query_sql) {
    Err(msg) =>
      if fmt == "json" {
        "{\"ok\":false,\"error\":" + json_escape(msg) + "}"
      } else {
        "ERROR: " + msg
      }
    Ok(out) =>
      if fmt == "json" {
        format_output_json(out)
      } else if fmt == "tsv" {
        format_output_tsv(out)
      } else {
        format_output_table(out)
      }
  }
}

///|
fn build_topn_db(n_rows : Int32) -> Result[@engine.Database, String] {
  let db = @engine.Database::new()
  match db.execute("CREATE TABLE items (id BIGINT, grp BIGINT, score BIGINT)") {
    Err(e) => return Err(e.message())
    Ok(_) => ()
  }
  let ids = FixedArray::make(n_rows, 0L)
  let grps = FixedArray::make(n_rows, 0L)
  let scores = FixedArray::make(n_rows, 0L)
  let mut state : Int64 = 123456789L
  for i = 0; i < n_rows; i = i + 1 {
    state = (state * 1103515245L + 12345L) & 0x7fffffffL
    ids[i] = (i + 1).to_int64()
    grps[i] = state % 16L
    scores[i] = state % 1000000L
  }
  let chunk = match
    @engine.Chunk::make(
      [
        @engine.LogicalType::BigInt,
        @engine.LogicalType::BigInt,
        @engine.LogicalType::BigInt,
      ],
      [
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(ids),
        ),
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(grps),
        ),
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(scores),
        ),
      ],
    ) {
    Ok(c) => c
    Err(msg) => return Err(msg)
  }
  match db.append_chunk("items", ["id", "grp", "score"], chunk) {
    Ok(_) => Ok(db)
    Err(msg) => Err(msg)
  }
}

///|
fn build_hashjoin_db(n_rows : Int32) -> Result[@engine.Database, String] {
  let db = @engine.Database::new()
  match db.execute("CREATE TABLE users (id BIGINT, region BIGINT)") {
    Err(e) => return Err(e.message())
    Ok(_) => ()
  }
  match
    db.execute("CREATE TABLE orders (oid BIGINT, uid BIGINT, amount BIGINT)") {
    Err(e) => return Err(e.message())
    Ok(_) => ()
  }
  let n_users = if n_rows / 10 > 64 { n_rows / 10 } else { 64 }
  let u_ids = FixedArray::make(n_users, 0L)
  let u_regs = FixedArray::make(n_users, 0L)
  for i = 0; i < n_users; i = i + 1 {
    u_ids[i] = (i + 1).to_int64()
    u_regs[i] = (i % 8).to_int64()
  }
  let u_chunk = match
    @engine.Chunk::make(
      [@engine.LogicalType::BigInt, @engine.LogicalType::BigInt],
      [
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(u_ids),
        ),
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(u_regs),
        ),
      ],
    ) {
    Ok(c) => c
    Err(msg) => return Err(msg)
  }
  match db.append_chunk("users", ["id", "region"], u_chunk) {
    Ok(_) => ()
    Err(msg) => return Err(msg)
  }
  let o_ids = FixedArray::make(n_rows, 0L)
  let o_uids = FixedArray::make(n_rows, 0L)
  let o_amts = FixedArray::make(n_rows, 0L)
  let mut state : Int64 = 987654321L
  for i = 0; i < n_rows; i = i + 1 {
    state = (state * 1103515245L + 12345L) & 0x7fffffffL
    o_ids[i] = (i + 1).to_int64()
    o_uids[i] = state % n_users.to_int64() + 1L
    o_amts[i] = state % 5000L + 10L
  }
  let o_chunk = match
    @engine.Chunk::make(
      [
        @engine.LogicalType::BigInt,
        @engine.LogicalType::BigInt,
        @engine.LogicalType::BigInt,
      ],
      [
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(o_ids),
        ),
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(o_uids),
        ),
        @engine.Column::from_data(
          @engine.LogicalType::BigInt,
          @engine.ColumnData::Int64(o_amts),
        ),
      ],
    ) {
    Ok(c) => c
    Err(msg) => return Err(msg)
  }
  match db.append_chunk("orders", ["oid", "uid", "amount"], o_chunk) {
    Ok(_) => Ok(db)
    Err(msg) => Err(msg)
  }
}

///|
fn run_bench_core(
  kind_id : Int32,
  n_rows : Int32,
) -> Result[@engine.QueryOutput, String] {
  if kind_id == 0 {
    let db = match build_topn_db(n_rows) {
      Ok(d) => d
      Err(e) => return Err(e)
    }
    exec_multi(
      db, "SELECT id, grp, score FROM items ORDER BY score DESC LIMIT 10",
    )
  } else if kind_id == 1 {
    let db = match build_hashjoin_db(n_rows) {
      Ok(d) => d
      Err(e) => return Err(e)
    }
    exec_multi(
      db, "SELECT u.region, COUNT(*) AS cnt, SUM(o.amount) AS total FROM orders o JOIN users u ON o.uid = u.id GROUP BY u.region ORDER BY total DESC",
    )
  } else {
    let db = match build_topn_db(n_rows) {
      Ok(d) => d
      Err(e) => return Err(e)
    }
    exec_multi(
      db, "SELECT grp, COUNT(*) AS cnt, SUM(score) AS total, MAX(score) AS peak FROM items GROUP BY grp ORDER BY total DESC LIMIT 8",
    )
  }
}

///|
/// JS-exported benchmark runner returning JSON rows.
/// kind_id: 0 = TopN, 1 = HashJoin, 2 = GroupBy
pub fn sql_bench_run(kind_id : Int32, n_rows : Int32) -> String {
  match run_bench_core(kind_id, n_rows) {
    Err(msg) => "{\"ok\":false,\"error\":" + json_escape(msg) + "}"
    Ok(out) => format_output_json(out)
  }
}

///|
/// Wasm-exported benchmark runner (pure linear-memory WebAssembly).
/// Returns result row count (>= 0) on success, or -1 on error.
pub fn wasm_bench_run(kind_id : Int32, n_rows : Int32) -> Int32 {
  match run_bench_core(kind_id, n_rows) {
    Err(_) => -1
    Ok(out) => {
      let mut total = 0
      for chunk in out.chunks {
        total = total + chunk.row_count
      }
      total
    }
  }
}
