# awsm-wat

[![CI](https://github.com/awsm-cr/awsm-wat/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-wat/actions/workflows/ci.yml)

WebAssembly text format (`.wat`) lexer, parser, and printer for Crystal, with exact IEEE 754 hex/decimal float parsing and WAT ↔ AST roundtripping.

Part of the [`awsm-cr`](https://github.com/awsm-cr) ecosystem.

## Installation

```yaml
dependencies:
  awsm-wat:
    github: awsm-cr/awsm-wat
```

## Usage

```crystal
require "awsm-wat"

wat = <<-WAT
(module
  (func (export "add") (param i32 i32) (result i32)
    local.get 0
    local.get 1
    i32.add
  )
)
WAT

mod = Awsm::Text::Parser.parse(wat)
puts Awsm::Text::Printer.print(mod)
```

## License

MIT — see [LICENSE](LICENSE).
