# Reads and writes text modules for run.cr. Reads one request per line:
#
#   print IN OUT    write the text of the binary module IN to OUT, and read it back
#   same TEXT IN    TEXT must be the same module as the binary module IN
#   accept TEXT     TEXT must be well-formed
#   reject TEXT     parsing TEXT must raise an Awsm::Error::Base
#
# Prints a line for each request that fails, and `DONE` and the request after each.
require "../src/awsm-wat"
require "awsm-wasm"

def encoding(mod, custom_sections = true) : Bytes
  mod.custom_sections.clear unless custom_sections
  Awsm::Binary::Encoder.encode(mod)
end

def decode(path) : Awsm::AST::Module
  Awsm::Binary::Parser.parse(File.open(path, &.getb_to_end))
end

# Returns what is wrong, if anything.
def check(action, input, argument) : String?
  case action
  when "print"
    mod = decode(input)
    text = Awsm::Text::Printer.print(mod)
    File.write(argument, text)
    "reads back differently" unless encoding(Awsm::Text::Parser.parse(text)) == encoding(mod)
  when "same"
    mod = Awsm::Text::Parser.parse(File.read(input))
    "differs from the binary" unless encoding(mod, false) == encoding(decode(argument), false)
  else
    Awsm::Text::Parser.parse(File.read(input))
    "accepted malformed input" if action == "reject"
  end
rescue error : Awsm::Error::Base
  "#{error.class}: #{error.message}" unless action == "reject"
rescue error
  "untyped #{error.class}: #{error.message}"
end

STDIN.each_line do |line|
  action, input, argument = (line.split('\t') + [""])[0, 3]
  check(action, input, argument).try { |problem| puts "#{input}\t#{problem}" }
  puts "DONE\t#{line}"
end
