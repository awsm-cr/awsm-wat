require "../../spec_helper"

private alias Kind = Awsm::Text::TokenKind

private def tokens(source : String) : Array({Kind, String})
  Awsm::Text::Lexer.new(source).tokenize.map { |token| {token.kind, token.text} }
end

private def expect_failure(source : String, message : String)
  expect_raises(Awsm::Text::ParserError, message) { Awsm::Text::Lexer.new(source).tokenize }
end

describe Awsm::Text::Lexer do
  it "splits expressions into tokens" do
    tokens(%[(func $f "text" -0x1.8p+3)]).should eq([
      {Kind::LeftParen, ""}, {Kind::Atom, "func"}, {Kind::Id, "f"}, {Kind::String, "text"},
      {Kind::Atom, "-0x1.8p+3"}, {Kind::RightParen, ""}, {Kind::EndOfFile, ""},
    ])
  end

  it "reads quoted identifiers" do
    tokens(%[$"a b" $"\\u{e9}"]).map(&.[1]).should eq(["a b", "é", ""])
    expect_failure(%[$""], "")
    expect_failure("$", "")
  end

  it "decodes escapes in strings" do
    Awsm::Text::Lexer.new(%["\\t\\n\\r\\"\\'\\\\\\u{1F600}\\00\\ff"]).next_token.text.to_slice
      .should eq("\t\n\r\"'\\😀\0".to_slice + Bytes[0xff])
  end

  it "rejects malformed strings" do
    expect_failure(%["abc], "")
    expect_failure(%["\\x"], "")
    expect_failure(%["\\u{d800}"], "malformed UTF-8 codepoint")
    expect_failure(%["\\u{110000}"], "malformed UTF-8 codepoint")
    expect_failure(%["a\nb"], "")
  end

  it "skips comments and white space" do
    tokens("a ;; ( \" \n (; b (; c ;) \" ;) d").map(&.[1]).should eq(["a", "d", ""])
    expect_failure("(; (; ;)", "unclosed comment")
  end

  it "skips annotations but for custom sections" do
    tokens(%[a (@other (b "c") $d) e]).map(&.[1]).should eq(["a", "e", ""])
    tokens(%[(@custom "x")])[0].should eq({Kind::Annotation, "custom"})
    expect_failure("(@other (a)", "")
  end

  it "requires space between tokens" do
    expect_failure(%["a""b"], "")
    expect_failure(%[a"b"], "")
  end

  it "rejects text that is not UTF-8" do
    expect_raises(Awsm::Text::ParserError, "file.wat:2:1: malformed UTF-8 encoding") do
      Awsm::Text::Lexer.new(String.new(Bytes[0x0a, 0xff]), "file.wat")
    end
  end

  it "locates tokens" do
    lexer = Awsm::Text::Lexer.new("module\nfunc\n  i32")
    lexer.tokenize.map { |token| lexer.location(token.offset).to_s }.should eq(["1:1", "2:1", "3:3", "3:6"])
  end

  it "prints tokens the way they are written" do
    Awsm::Text::Lexer.new(%[($a "b" c)(@custom)]).tokenize.map(&.to_s)
      .should eq(["(", "$a", %["b"], "c", ")", "(@custom", ")", "end of file"])
  end
end
