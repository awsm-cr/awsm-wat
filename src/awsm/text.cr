require "./text/lexer"
require "./text/parser"
require "./text/printer"

# The `Awsm::Text` module provides tools for working with WebAssembly Text (WAT) format.
#
# WAT is the human-readable text representation of WebAssembly modules. This module
# provides a complete implementation of:
# - Lexical analysis (tokenization) of WAT source code
# - Parsing WAT into an Abstract Syntax Tree (AST)
# - Printing AST back to WAT format
#
# ## Example
#
# ```
# # Parse WAT source code
# source = <<-WAT
#   (module
#     (func $add (param $a i32) (param $b i32) (result i32)
#       local.get $a
#       local.get $b
#       i32.add))
#   WAT
#
# # Parse to AST
# mod = Awsm::Text::Parser.parse(source)
#
# # Print back to WAT
# wat = Awsm::Text::Printer.print(mod)
# ```
#
# ## WAT Format Overview
#
# The WebAssembly text format uses S-expressions (parenthesized expressions) to
# represent module structure and instructions. Key elements include:
#
# - **Module structure**: types, imports, functions, tables, memories, globals, exports
# - **Instructions**: Represented as keywords (e.g., `i32.add`, `local.get`)
# - **Identifiers**: Named references starting with `$` (e.g., `$func_name`)
# - **Comments**: Line comments (`;;`) and block comments (`(; ... ;)`)
#
# ## See Also
#
# - `Awsm::Text::Lexer` - Tokenizes WAT source code
# - `Awsm::Text::Parser` - Parses tokens into AST
# - `Awsm::Text::Printer` - Converts AST back to WAT format
module Awsm::Text
end
