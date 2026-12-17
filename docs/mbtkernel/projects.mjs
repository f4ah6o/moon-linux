/**
 * Sample MoonBit projects (MoonBit v1.0 syntax) for the wasm2moon unkernel
 * mbtkernel playground and live comparison.
 */

export const SMALL_PROJECT = {
  id: "hello",
  name: "Hello + Fib (2 packages)",
  description: "ライブラリ + 実行可能エントリポイントの最小 2 パッケージ構成。",
  files: {
    "moon.mod": `name = "demo/hello"\nversion = "0.1.0"\n`,
    "moon.pkg": `\n`,
    "lib.mbt": `///|
pub fn fib(n : Int) -> Int {
  if n <= 1 {
    n
  } else {
    fib(n - 1) + fib(n - 2)
  }
}

///|
pub fn greet(who : String) -> String {
  "Hello, \\{who}! fib(20) = \\{fib(20)}"
}
`,
    "lib_test.mbt": `///|
test "fib sequence" {
  assert_eq(@hello.fib(0), 0)
  assert_eq(@hello.fib(1), 1)
  assert_eq(@hello.fib(10), 55)
  assert_eq(@hello.fib(15), 610)
}
`,
    "cmd/main/moon.pkg": `import {\n  "demo/hello" @lib,\n}\n\npkgtype(kind: "executable")\n`,
    "cmd/main/main.mbt": `///|
fn main {
  println(@lib.greet("MoonBit on wasm2moon unkernel"))
}
`,
  },
};

export const MEDIUM_PROJECT = {
  id: "exprlang",
  name: "Mini Expression Evaluator (4 packages)",
  description: "トークン・字句解析・AST 畳み込み・評価器の 4 パッケージ構成。",
  files: {
    "moon.mod": `name = "demo/exprlang"\nversion = "0.1.0"\n`,
    "ast/moon.pkg": `\n`,
    "ast/ast.mbt": `///|
#derive(Eq, Debug)
pub(all) enum Op {
  Add
  Sub
  Mul
  Div
}

///|
#derive(Eq, Debug)
pub(all) enum Expr {
  Lit(Int)
  Bin(Op, Expr, Expr)
}

///|
pub fn fold(e : Expr) -> Expr {
  match e {
    Lit(_) => e
    Bin(op, l, r) =>
      match (fold(l), fold(r)) {
        (Lit(a), Lit(b)) =>
          match op {
            Add => Lit(a + b)
            Sub => Lit(a - b)
            Mul => Lit(a * b)
            Div => if b != 0 { Lit(a / b) } else { Bin(op, Lit(a), Lit(b)) }
          }
        (lf, rf) => Bin(op, lf, rf)
      }
  }
}

///|
pub fn count(e : Expr) -> Int {
  match e {
    Lit(_) => 1
    Bin(_, l, r) => 1 + count(l) + count(r)
  }
}
`,
    "eval/moon.pkg": `import {\n  "demo/exprlang/ast",\n}\n`,
    "eval/eval.mbt": `///|
pub fn eval_expr(e : @ast.Expr) -> Int {
  match @ast.fold(e) {
    Lit(n) => n
    Bin(op, l, r) => {
      let a = eval_expr(l)
      let b = eval_expr(r)
      match op {
        Add => a + b
        Sub => a - b
        Mul => a * b
        Div => if b == 0 { 0 } else { a / b }
      }
    }
  }
}
`,
    "eval/eval_test.mbt": `///|
test "constant folding and evaluation" {
  let e : @ast.Expr = Bin(Add, Bin(Mul, Lit(6), Lit(7)), Lit(58))
  assert_eq(@ast.count(e), 5)
  assert_eq(@ast.count(@ast.fold(e)), 1)
  assert_eq(@eval.eval_expr(e), 100)
}
`,
    "cmd/main/moon.pkg": `import {\n  "demo/exprlang/ast",\n  "demo/exprlang/eval",\n}\n\npkgtype(kind: "executable")\n`,
    "cmd/main/main.mbt": `///|
fn main {
  let e : @ast.Expr = Bin(Add, Bin(Mul, Lit(6), Lit(7)), Bin(Sub, Lit(100), Lit(42)))
  let raw = @ast.count(e)
  let folded = @ast.count(@ast.fold(e))
  let value = @eval.eval_expr(e)
  println("expr => \\{value} (nodes: \\{raw} -> \\{folded})")
}
`,
  },
};

export const PROJECTS = {
  hello: SMALL_PROJECT,
  exprlang: MEDIUM_PROJECT,
};
