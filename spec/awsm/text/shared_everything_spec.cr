require "../../spec_helper"

private def parse(source : String) : Awsm::AST::Module
  Awsm::Text::Parser.parse("(module #{source})")
end

# Requires that the text of *mod* gives the same module.
private def print(mod : Awsm::AST::Module) : String
  text = Awsm::Text::Printer.print(mod)
  Awsm::Binary::Encoder.encode(Awsm::Text::Parser.parse(text)).should eq Awsm::Binary::Encoder.encode(mod)
  text
end

describe "Shared everything" do
  it "reads and prints shared types" do
    text = print(parse(<<-WAT))
      (type $f (shared (func (param (ref (shared any)) (shared eqref)))))
      (type $s (sub (shared (struct (field (ref null $f))))))
      WAT
    text.should contain "(shared (func (param (ref (shared any)) (ref null (shared eq)))))"
    text.should contain "(sub (shared (struct"
  end

  it "reads and prints shared tables, globals and memories" do
    mod = parse(<<-WAT)
      (global (shared i32) (i32.const 0))
      (global (shared mut i32) (i32.const 0))
      (global (shared (mut i32)) (i32.const 0))
      (table shared 1 2 (shared funcref))
      (table shared i64 1 (shared funcref))
      (table shared (shared funcref) (elem (ref.null (shared func))))
      (memory shared 1 2)
      (memory shared i64 1 2)
      WAT
    mod.globals.map { |global| {global.global_type.mutable, global.global_type.shared?} }.should eq [{false, true}, {true, true}, {true, true}]
    mod.tables.all?(&.table_type.shared?).should be_true
    mod.memories.all?(&.shared?).should be_true
    mod.elements.first.shared?.should be_true
    print(mod).scan("(shared mut i32)").size.should eq 2
  end

  it "reads and prints shared segments" do
    mod = parse(<<-WAT)
      (memory 1)
      (elem (shared (ref null (shared func))))
      (elem declare (shared (shared funcref)))
      (elem (shared funcref))
      (data shared "a")
      (data (i32.const 0) shared "b")
      (data "c")
      WAT
    mod.elements.map(&.shared?).should eq [true, true, false]
    mod.data.map(&.shared?).should eq [true, true, false]
    print(mod)
  end

  it "reads and prints every atomic access to an object" do
    Awsm::AST::AtomicObjectOpcode.each do |opcode|
      immediates = {"global" => "$g", "table" => "$t", "struct" => "$s $x", "array" => "$a"}[opcode.place.to_s.downcase]
      {"seqcst" => "seqcst", "acqrel" => "acqrel", "acq_rel" => "acqrel"}.each do |ordering, printed|
        mod = parse(<<-WAT)
          (type $a (array i32)) (type $s (struct (field $x i32)))
          (global $g i32 (i32.const 0)) (table $t 1 anyref)
          (func pause #{opcode.to_name} #{ordering} #{immediates})
          WAT
        print(mod).should contain "#{opcode.to_name} #{printed} "
      end
      expect_raises(Awsm::Text::ParserError, "memory ordering") { parse("(func #{opcode.to_name} relaxed 0)") }
    end
  end

  it "reads and prints ref.i31_shared" do
    print(parse("(func ref.i31_shared)")).should contain "ref.i31_shared"
  end
end
