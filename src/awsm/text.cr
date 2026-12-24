require "./text/parser"
require "./text/printer"

# Reads and writes modules in the WebAssembly text format (WAT).
#
# ```
# mod = Awsm::Text::Parser.parse("(module (func (result i32) (i32.const 1)))")
# wat = Awsm::Text::Printer.print(mod)
# ```
module Awsm::Text
end
