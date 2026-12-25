# Checks the text format with the official WebAssembly testsuite.
#
#     crystal build --release conformance/roundtrip.cr -o roundtrip
#     crystal run conformance/run.cr -- ./roundtrip
#
# Every valid module of the suite is printed. The output must read back to the same module
# with awsm's parser, and with `wasm-tools parse` to one that prints exactly like the
# original. awsm must also read what `wasm-tools print` writes, accept every module that
# the suite gives as text, and reject every malformed one with a typed error. There is no
# list of known failures.
#
# Needs `wasm-tools` on PATH (or WASM_TOOLS).
require "awsm-ast/conformance/testsuite"
require "awsm-ast/conformance/printed"

# A valid binary module, and what the names of files begin with that are made of it.
record Valid, original : String, output : String do
  # The text that awsm writes.
  def ours : String
    "#{output}.wat"
  end

  # The text that wasm-tools writes.
  def theirs : String
    "#{output}.theirs.wat"
  end

  def problem(tools : String) : String?
    return "#{original}\twas not printed" unless File.exists?(ours)
    binary = "#{output}.wasm"
    outcome = Driver.run(tools, ["parse", ours, "-o", binary])
    return "#{original}\toutput is not accepted: #{outcome.ending} #{outcome.error.strip[0, 200]}" unless outcome.success?
    Printed.difference(tools, original, binary).try { |difference| "#{original}\toutput #{difference}" }
  end
end

Testsuite.main("run", "roundtrip.cr", __DIR__) do |checker, tools, work, jobs|
  output = Driver.empty(File.join(work, "text"))
  valid, quoted, malformed = [] of Valid, [] of String, [] of String
  Testsuite.scripts(work, tools, jobs).each do |script|
    script.modules.each do |type, path|
      if path.ends_with?(".wat")
        case type
        when "assert_malformed" then malformed << path
        when "assert_invalid" # The validator's business.
        else quoted << path
        end
      elsif !type.in?("assert_malformed", "assert_invalid")
        valid << Valid.new(path, File.join(output, "#{script.file_name}_#{File.basename(path, ".wasm")}"))
      end
    end
  end
  Driver.fail("there are no modules") if valid.empty? || quoted.empty? || malformed.empty?
  Driver.map(valid, jobs) { |mod| Driver.run!(tools, ["print", mod.original, "-o", mod.theirs]) }
  requests = valid.map { |mod| "print\t#{mod.original}\t#{mod.ours}" }
  requests.concat(valid.map { |mod| "same\t#{mod.theirs}\t#{mod.original}" })
  requests.concat(quoted.map { |path| "accept\t#{path}" }).concat(malformed.map { |path| "reject\t#{path}" })
  problems, _ = Testsuite.ask(checker, requests)
  problems.concat(Driver.map(valid, jobs, &.problem(tools)).compact)
  {problems, "#{valid.size} binary, #{quoted.size} text and #{malformed.size} malformed modules"}
end
