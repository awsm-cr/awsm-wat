require "../../spec_helper"

private def sections(source : String, names = false) : Array({String, Bytes})
  Awsm::Text::Parser.parse(source, names: names).custom_sections.map { |section| {section.name, section.data} }
end

private def expect_malformed(message : String, source : String)
  expect_raises(Awsm::Text::ParserError, message) { Awsm::Text::Parser.parse(source) }
end

describe "Annotations" do
  it "makes a custom section of names" do
    sections(%[(module $m (@name "Modül") (func (@name "λ")) (func $g) (tag $t (@name "θ")))]).should eq [
      {"name", Bytes[0, 7, 6, 'M'.ord, 'o'.ord, 'd'.ord, 0xc3, 0xbc, 'l'.ord, 1, 5, 1, 0, 2, 0xce, 0xbb, 11, 5, 1, 0, 2, 0xce, 0xb8]},
    ]
    sections("(module $m (func $f (param $p i32)))").should be_empty
  end

  it "includes identifiers if asked to" do
    source = <<-WAT
      (module $m
        (type $t (struct (field $a i32) (field i32) (field $b i32)))
        (import "" "" (func $f (param $dropped i32)))
        (func $g (param $p i32) (param i32) (local $l (@name "local") i64)
          (if $outer (block $first (result i32) (i32.const 0)) (then (loop) (block (@name "last")))))
        (table $table 0 funcref) (memory $memory 0) (global $global i32 (i32.const 0))
        (elem $elem func) (data $data "") (tag $tag))
      WAT
    name = ->(text : String) { [text.bytesize.to_u8] + text.bytes }
    map = ->(names : Array({Int32, String})) { [names.size.to_u8] + names.flat_map { |index, text| [index.to_u8] + name.call(text) } }
    contents = {
      0 => name.call("m"), 1 => map.call([{0, "f"}, {1, "g"}]),
      2 => [1_u8, 1_u8] + map.call([{0, "p"}, {2, "local"}]),
      # In the order of the binary format, where conditions come first.
      3 => [1_u8, 1_u8] + map.call([{0, "first"}, {1, "outer"}, {3, "last"}]),
      4 => map.call([{0, "t"}]), 5 => map.call([{0, "table"}]), 6 => map.call([{0, "memory"}]), 7 => map.call([{0, "global"}]),
      8 => map.call([{0, "elem"}]), 9 => map.call([{0, "data"}]), 10 => [1_u8, 0_u8] + map.call([{0, "a"}, {2, "b"}]), 11 => map.call([{0, "tag"}]),
    }
    bytes = contents.flat_map { |number, content| [number.to_u8, content.size.to_u8] + content }
    sections(source, names: true).should eq [{"name", bytes.to_unsafe.to_slice(bytes.size)}]
  end

  it "prefers the section that the source has" do
    sections(%[(module $m (@custom "name" "\\00\\01\\00") (func $f (@name "g")))], names: true).should eq [{"name", Bytes[0, 1, 0]}]
  end

  it "rejects names where nothing is defined" do
    expect_malformed("multiple names of a module", %[(module (@name "M1") (@name "M2"))])
    expect_malformed("misplaced @name annotation", %[(module (func) (@name "M"))])
    expect_malformed("unexpected token (@name", %[(module (start $f (@name "M")) (func $f))])
    expect_malformed("unexpected token (@name", %[(module (func $f (@name "a") (@name "b")))])
    expect_malformed("malformed UTF-8", %[(module (func $f (@name "\\ff")))])
  end

  it "checks branch hints" do
    hint = %[(@metadata.code.branch_hint "\\01")]
    {"(block (br_if 0 (i32.const 1)))", "(block i32.const 1 br_if 0)", "(if (i32.const 1) (then))", "i32.const 1 if end"}.each do |code|
      hinted = code.sub(/\(?(br_if|if)/) { |branch| "#{hint} #{branch}" }
      Awsm::Text::Parser.parse("(func #{hinted})").functions.first.body.size.should eq Awsm::Text::Parser.parse("(func #{code})").functions.first.body.size
    end
    expect_malformed("invalid target", "(func (block #{hint} (br 0)))")
    expect_malformed("invalid target", "(func #{hint})")
    expect_malformed("duplicate annotation", "(func #{hint} #{hint} (if (i32.const 1) (then)))")
    expect_malformed("unexpected token (@metadata.code.branch_hint", "(module #{hint})")
    expect_malformed("a branch hint must be", %[(func (@metadata.code.branch_hint "\\02") (if (i32.const 1) (then)))])
  end

  it "ignores others" do
    sections(%[(module (@other (@name "x") "y" ,;) (func $f (@producers)))]).should be_empty
  end
end
