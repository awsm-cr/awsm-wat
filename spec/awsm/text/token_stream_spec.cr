require "../../spec_helper"

private alias TokenStream = Awsm::Text::TokenStream

describe Awsm::Text::TokenStream do
  it "reads expressions" do
    tokens = TokenStream.new(%[(memory $m 1 0x10) (data "a" "\\ff") end])
    tokens.opening?("memory").should be_true
    tokens.open?("data").should be_false
    tokens.open("memory")
    tokens.index?.should be_true
    tokens.id?.try(&.text).should eq("m")
    tokens.id?.should be_nil
    tokens.number?.should be_true
    tokens.u64.should eq(1)
    tokens.closing?.should be_false
    tokens.u32.should eq(16)
    tokens.close
    tokens.open("data")
    tokens.strings.should eq(Bytes[0x61, 0xff])
    tokens.close
    tokens.keyword?("else").should be_false
    tokens.keyword?("end").should be_true
    tokens.peek.kind.end_of_file?.should be_true
    tokens.next.kind.end_of_file?.should be_true
    tokens.peek(5).kind.end_of_file?.should be_true
  end

  it "reads strings, names and keywords" do
    tokens = TokenStream.new(%["\\ff" "é" word "\\ff"])
    tokens.string.to_slice.should eq(Bytes[0xff])
    tokens.name.should eq("é")
    tokens.keyword.should eq("word")
    expect_raises(Awsm::Text::ParserError, "1:17: malformed UTF-8 encoding") { tokens.name }
  end

  it "reads numbers" do
    tokens = TokenStream.new("-1 1.5 0x1p-1 4294967296")
    tokens.integer(8).should eq(255)
    tokens.f32.should eq(1.5)
    tokens.f64.should eq(0.5)
    expect_raises(Awsm::Text::ParserError, "1:15: constant out of range") { tokens.u32 }
  end

  it "can go back" do
    tokens = TokenStream.new("a b")
    start = tokens.position
    tokens.next
    tokens.position = start
    tokens.keyword.should eq("a")
  end

  it "reports where problems are" do
    tokens = TokenStream.new("a\n b", "f.wat")
    tokens.next
    tokens.location.should eq(Awsm::Text::Location.new(2, 2))
    expect_raises(Awsm::Text::ParserError, "f.wat:2:2: unexpected token b") { tokens.unexpected }
    expect_raises(Awsm::Text::ParserError, "f.wat:2:2: unexpected token b") { tokens.open("a") }
    expect_raises(Awsm::Text::ParserError, "f.wat:2:2: unexpected token b") { tokens.close }
    expect_raises(Awsm::Text::ParserError, "f.wat:2:2: unexpected token b") { tokens.u64 }
    error = expect_raises(Awsm::Text::ParserError, "f.wat:2:2: no") { tokens.fail("no") }
    error.location.line.should eq(2)
  end
end
