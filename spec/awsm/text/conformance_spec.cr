require "../../spec_helper"

describe "WebAssembly Text Format (WAT) Conformance" do
  describe "IEEE 754 float literal parsing" do
    it "parses hex floats, inf, -inf, -0.0, and nan accurately" do
      wat = <<-WAT
      (module
        (func (result f32) (f32.const 0x1.fffffep+127))
        (func (result f32) (f32.const -0x0p+0))
        (func (result f64) (f64.const inf))
        (func (result f64) (f64.const -inf))
        (func (result f64) (f64.const nan))
      )
      WAT
      mod = Awsm::Text::Parser.parse(wat)
      mod.functions.size.should eq(5)

      f32_max = mod.functions[0].body[0].as(Awsm::AST::F32ConstInstruction).value
      f32_max.unsafe_as(UInt32).should eq(0x7f7fffff_u32)

      f32_neg_zero = mod.functions[1].body[0].as(Awsm::AST::F32ConstInstruction).value
      f32_neg_zero.unsafe_as(UInt32).should eq(0x80000000_u32)

      f64_pos_inf = mod.functions[2].body[0].as(Awsm::AST::F64ConstInstruction).value
      f64_pos_inf.infinite?.should eq(1)

      f64_neg_inf = mod.functions[3].body[0].as(Awsm::AST::F64ConstInstruction).value
      f64_neg_inf.infinite?.should eq(-1)

      f64_nan = mod.functions[4].body[0].as(Awsm::AST::F64ConstInstruction).value
      f64_nan.nan?.should be_true
    end
  end

  describe "comments, folded s-expressions, and string escapes" do
    it "handles nested block comments and line comments" do
      wat = <<-WAT
      (; outer (; nested ;) still outer ;)
      (module ;; trailing line comment
        (func (export "f") (param $x i32) (result i32)
          local.get $x
          i32.const 1
          i32.add
        )
      )
      WAT
      mod = Awsm::Text::Parser.parse(wat)
      mod.exports.first.name.should eq("f")
      mod.functions.first.body.size.should eq(3)
    end

    it "roundtrips WAT -> AST -> printed WAT -> AST" do
      wat = <<-WAT
      (module
        (memory 1 2)
        (global $g (mut i32) (i32.const 10))
        (func (export "inc") (param $n i32) (result i32)
          global.get $g
          local.get $n
          i32.add
          global.set $g
          global.get $g
        )
      )
      WAT
      mod1 = Awsm::Text::Parser.parse(wat)
      printed = Awsm::Text::Printer.print(mod1)
      mod2 = Awsm::Text::Parser.parse(printed)

      mod2.memories.size.should eq(mod1.memories.size)
      mod2.globals.size.should eq(mod1.globals.size)
      mod2.functions.size.should eq(mod1.functions.size)
      mod2.exports.first.name.should eq("inc")
    end
  end
end
