///|
pub fn summarize(m : WasmModule) -> String {
  let mut num_imp_funcs = 0
  for imp in m.imports {
    match imp.desc {
      Func(_) => num_imp_funcs += 1
      _ => ()
    }
  }
  let mut total_data = 0
  for d in m.datas {
    total_data += d.data.length()
  }
  "types=\{m.types.length()}, import_funcs=\{num_imp_funcs}, defined_funcs=\{m.codes.length()}, globals=\{m.globals.length()}, exports=\{m.exports.length()}, data_segs=\{m.datas.length()} (\{total_data} bytes), custom_secs=\{m.customs.length()}, func_names=\{m.func_names.length()}"
}
