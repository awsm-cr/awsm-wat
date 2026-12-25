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

private def round_trip(source : String) : {Bytes, Bytes}
  mod = Awsm::Text::Parser.parse(source)
  {Awsm::Binary::Encoder.encode(mod), Awsm::Binary::Encoder.encode(Awsm::Text::Parser.parse(Awsm::Text::Printer.print(mod)))}
end

describe "WebAssembly 3.0 text" do
  {
    "garbage collected types" => <<-WAT,
      (module
        (rec
          (type $list (sub (struct (field $next (mut (ref null $list))) (field i8))))
          (type $long (sub final $list (struct (field (mut (ref null $list))) (field i8) (field i64)))))
        (type $bytes (array (mut i8)))
        (func (param (ref $list)) (result i32)
          (struct.get_u $list 1 (local.get 0))
          (drop (ref.test (ref null $long) (local.get 0)))
          (drop (block (result (ref $long)) (br_on_cast 0 (ref $list) (ref $long) (local.get 0)) unreachable))
          (drop (array.new_fixed $bytes 2 (i32.const 1) (i32.const 2)))))
      WAT
    "exceptions and tail calls" => <<-WAT,
      (module
        (tag $t (param i32))
        (func $f (result i32)
          (block $h (result i32) (try_table (catch $t $h) (catch_all 1) (throw $t (i32.const 1))) (return_call $f))))
      WAT
    "several memories with 64-bit addresses" => <<-WAT,
      (module
        (memory $a i64 1 2) (memory $b (data "x"))
        (table i64 1 funcref)
        (func (memory.copy $b $b (i32.const 0) (i32.const 0) (i32.const 1)) (drop (i64.load8_s $a offset=0x100000000 (i64.const 0)))))
      WAT
    "vectors" => <<-WAT,
      (module (memory 1) (func (result v128)
        (i8x16.shuffle 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 31 (v128.const f32x4 1 nan -inf 0x1p-3) (v128.const i8x16 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 -1))
        (v128.load16_lane align=1 3 (i32.const 0) (local.get 0))) )
      WAT
    "custom sections and element expressions" => <<-WAT,
      (module
        (@custom "note" (after func) "a\\00b")
        (func $f)
        (table $t 2 (ref null func) (ref.null func))
        (elem $e (ref null func) (item ref.func $f) (ref.null func))
        (elem declare func $f))
      WAT
  }.each do |name, source|
    it "round trips #{name}" do
      source = source.gsub("(local.get 0))) )", "(v128.const i64x2 0 0))))") if name == "vectors"
      original, printed = round_trip(source)
      printed.should eq(original)
    end
  end

  it "accepts fields without a surrounding module" do
    Awsm::Text::Parser.parse(%[(func (export "f"))]).exports.size.should eq(1)
  end

  it "rejects malformed text with a typed error" do
    ["(module", "(module) (module)", "(func", "(func (i32.const))", "(func i32.const 0x1_00000000)", "(func br $x)",
     "(func $a) (func $a)", "(func end)", "(func block $a end $b)", "(func unknown)", "(bogus)",
     "(func) (import \"a\" \"b\" (func))", "(func (i32.load align=3 (i32.const 0)))"].each do |source|
      expect_raises(Awsm::Text::ParserError) { Awsm::Text::Parser.parse(source) }
    end
  end

  it "limits the nesting of blocks but not of folded instructions" do
    nested = ->(depth : Int32) { "(func #{"(block " * depth}#{")" * depth})" }
    original, printed = round_trip(nested.call(4000))
    printed.should eq(original)
    expect_raises(Awsm::Text::ParserError, "nested more than 4096 deep") { Awsm::Text::Parser.parse(nested.call(100_000)) }

    folded = "(func (drop #{"(i32.eqz " * 100_000}(i32.const 0)#{")" * 100_000}))"
    Awsm::Text::Parser.parse(folded).functions[0].body.size.should eq(100_002)
  end

  it "prints with the given indentation" do
    mod = Awsm::Text::Parser.parse("(memory 1)")
    String.build { |io| Awsm::Text::Printer.new(io, "\t").print(mod) }.should eq("(module\n\t(memory (;0;) 1))")
  end
end

describe "Keywords of the text format" do
  it "tells them from identifiers and strings with the same text" do
    {
      %[(module (func $nop))]                         => true,
      %[(module (func $f $nop))]                      => false,
      %[(module (func ($nop)))]                       => false,
      %[(module (func "nop"))]                        => false,
      %[(module ($func))]                             => false,
      %[(module (func) (export "f" ($func 0)))]       => false,
      %[(module (import "m" "f" ("func")))]           => false,
      %[(module (func (v128.const $i64x2 0 0) drop))] => false,
    }.each do |source, valid|
      if valid
        Awsm::Text::Parser.parse(source)
      else
        expect_raises(Awsm::Text::ParserError, "unexpected token") { Awsm::Text::Parser.parse(source) }
      end
    end
  end
end
