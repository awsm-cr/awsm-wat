require "../../spec_helper"

private def atomic(code : String) : Awsm::AST::AtomicMemInstruction
  Awsm::Text::Parser.parse("(module (memory 1 1 shared) (func #{code}))").functions.first.body.first.as(Awsm::AST::AtomicMemInstruction)
end

describe "Threads" do
  it "reads and prints shared memories" do
    mod = Awsm::Text::Parser.parse(<<-WAT)
      (module
        (import "m" "a" (memory 1 2 shared))
        (memory (import "m" "b") i64 1 2 shared)
        (memory (export "c") 1 2 shared)
        (memory 1 2))
      WAT
    imports = mod.imports.map(&.descriptor.as(Awsm::AST::Import::MemoryImport).mem_type)
    (imports + mod.memories).map(&.shared?).should eq [true, true, true, false]
    imports[1].limits.memory64?.should be_true
    text = Awsm::Text::Printer.print(mod)
    text.scan(/1 2 shared\)/).size.should eq 3
    printed = Awsm::Text::Parser.parse(text)
    Awsm::Binary::Encoder.encode(printed).should eq Awsm::Binary::Encoder.encode(mod)
  end

  it "does not accept other shared things" do
    ["(table 1 2 shared funcref)", "(table 1 2 funcref shared)", "(memory shared 1 2)", "(memory 1 2 shared shared)"].each do |field|
      expect_raises(Awsm::Text::ParserError) { Awsm::Text::Parser.parse("(module #{field})") }
    end
  end

  it "aligns atomic instructions naturally unless told otherwise" do
    {"i32.atomic.load8_u" => 0, "i64.atomic.rmw16.add_u" => 1, "memory.atomic.notify" => 2, "memory.atomic.wait32" => 2,
     "i64.atomic.store" => 3, "memory.atomic.wait64" => 3}.each do |name, align|
      instruction = atomic(name)
      {instruction.name, instruction.memarg.align, instruction.memarg.offset}.should eq({name, align, 0})
    end
    memarg = atomic("i32.atomic.rmw.cmpxchg offset=8 align=1").memarg
    {memarg.align, memarg.offset}.should eq({0, 8})
  end

  it "prints what it reads for every atomic instruction" do
    Awsm::AST::AtomicOpcode.each do |opcode|
      immediate = opcode.atomic_fence? ? "" : " offset=4"
      mod = Awsm::Text::Parser.parse("(module (memory 1 1 shared) (func #{opcode.to_name}#{immediate}))")
      text = Awsm::Text::Printer.print(mod)
      text.should contain(" #{opcode.to_name}#{immediate})")
      Awsm::Binary::Encoder.encode(Awsm::Text::Parser.parse(text)).should eq Awsm::Binary::Encoder.encode(mod)
    end
  end
end
