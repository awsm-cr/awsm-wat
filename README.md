# awsm-wat

[![CI](https://github.com/awsm-cr/awsm-wat/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-wat/actions/workflows/ci.yml)

WebAssembly text format (`.wat`) lexer, parser, and printer in pure Crystal. Translates between human-readable `.wat` source code and [`awsm-ast`](https://github.com/awsm-cr/awsm-ast) `AST::Module` structures.

## Features & Capabilities

- **WAT Lexer & Parser (`Awsm::Text::Lexer`, `Awsm::Text::Parser`)**:
  - All of WebAssembly 3.0 and the threads proposal, with `(@custom ...)` sections, `(@name ...)`, which end up in the custom section `name`, and `(@metadata.code.branch_hint ...)`, which are checked and then dropped. Other annotations are ignored
  - With `names: true`, `$ids` end up in the custom section `name` too, for debuggers and stack traces
  - The text of the unfinished [shared-everything-threads](https://github.com/WebAssembly/shared-everything-threads) proposal, which the validator rejects unless told otherwise
  - Parses modules, types, imports, exports, functions, locals, parameters, results, tables, memories, globals, start, element/data segments, and inline abbreviations
  - Exact IEEE 754 `f32`/`f64` literal parsing including hexadecimal floats (`0x1.fffffep+127`), negative zero (`-0x0p+0`), `inf`, `-inf`, and `nan` / `nan:0x...` payloads
  - Nested block comments `(; ... (; ... ;) ... ;)` and line comments `;; ...`
  - Symbolic `$name` resolution for functions, locals, globals, types, memories, tables, and branch labels
  - Raises `Awsm::Text::ParserError` with the location of the problem for malformed text
  - String literal escape decoding (`\00`, `\n`, `\t`, `\u{...}`)
- **WAT Printer (`Awsm::Text::Printer`)**:
  - Disassembles any `AST::Module` (including modules decoded from `.wasm` via [`awsm-wasm`](https://github.com/awsm-cr/awsm-wasm)) into clean, indented `.wat` text that roundtrips back through `Awsm::Text::Parser`

## Installation

Add `awsm-wat` to your `shard.yml`:

```yaml
dependencies:
  awsm-wat:
    github: awsm-cr/awsm-wat
    version: ~> 0.1.0
```

Run `shards install`.

## Usage

### Parsing WAT to AST and Pretty-Printing

```crystal
require "awsm-wat"

wat = <<-WAT
(module
  (memory 1 2)
  (global $counter (mut i32) (i32.const 0))
  (func (export "inc") (param $delta i32) (result i32)
    global.get $counter
    local.get $delta
    i32.add
    global.set $counter
    global.get $counter
  )
)
WAT

mod = Awsm::Text::Parser.parse(wat)
puts Awsm::Text::Printer.print(mod)
```

### Disassembling a Binary `.wasm` Module to WAT

```crystal
require "awsm-wasm"
require "awsm-wat"

mod = Awsm::Binary::Parser.parse(File.read("program.wasm").to_slice)
File.write("program.wat", Awsm::Text::Printer.print(mod))
```

## Development & Testing

```bash
crystal spec
crystal tool format --check

# Print and parse every module of the official testsuite (needs wasm-tools)
crystal build conformance/roundtrip.cr -o roundtrip && crystal run conformance/run.cr -- ./roundtrip
```

## License

MIT — see [LICENSE](LICENSE).
