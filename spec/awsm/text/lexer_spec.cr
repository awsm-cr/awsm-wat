require "../../spec_helper"

describe "Awsm::Text::Lexer" do
  describe "basic tokens" do
    it "tokenizes parentheses" do
      lexer = Awsm::Text::Lexer.new("( )")
      tokens = lexer.tokenize

      tokens.size.should eq(3) # ( ) EOF
      tokens[0].type.should eq(Awsm::Text::TokenType::LParen)
      tokens[1].type.should eq(Awsm::Text::TokenType::RParen)
      tokens[2].type.should eq(Awsm::Text::TokenType::EOF)
    end

    it "tokenizes keywords" do
      lexer = Awsm::Text::Lexer.new("module func i32")
      tokens = lexer.tokenize

      tokens.size.should eq(4) # module func i32 EOF
      tokens[0].type.should eq(Awsm::Text::TokenType::Keyword)
      tokens[0].value.should eq("module")
      tokens[1].type.should eq(Awsm::Text::TokenType::Keyword)
      tokens[1].value.should eq("func")
      tokens[2].type.should eq(Awsm::Text::TokenType::Keyword)
      tokens[2].value.should eq("i32")
    end

    it "tokenizes identifiers" do
      lexer = Awsm::Text::Lexer.new("$foo $bar_123")
      tokens = lexer.tokenize

      tokens.size.should eq(3) # $foo $bar_123 EOF
      tokens[0].type.should eq(Awsm::Text::TokenType::Identifier)
      tokens[0].value.should eq("$foo")
      tokens[1].type.should eq(Awsm::Text::TokenType::Identifier)
      tokens[1].value.should eq("$bar_123")
    end
  end

  describe "numbers" do
    it "tokenizes decimal integers" do
      lexer = Awsm::Text::Lexer.new("42 -10 +5")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::Integer)
      tokens[0].value.should eq("42")
      tokens[1].type.should eq(Awsm::Text::TokenType::Integer)
      tokens[1].value.should eq("-10")
      tokens[2].type.should eq(Awsm::Text::TokenType::Integer)
      tokens[2].value.should eq("+5")
    end

    it "tokenizes hex integers" do
      lexer = Awsm::Text::Lexer.new("0xFF 0x10")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::Integer)
      tokens[0].value.should eq("0xFF")
      tokens[1].type.should eq(Awsm::Text::TokenType::Integer)
      tokens[1].value.should eq("0x10")
    end

    it "tokenizes decimal floats" do
      lexer = Awsm::Text::Lexer.new("3.14 -2.5 1.0e10")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::Float)
      tokens[0].value.should eq("3.14")
      tokens[1].type.should eq(Awsm::Text::TokenType::Float)
      tokens[1].value.should eq("-2.5")
      tokens[2].type.should eq(Awsm::Text::TokenType::Float)
      tokens[2].value.should eq("1.0e10")
    end

    it "tokenizes special float values" do
      lexer = Awsm::Text::Lexer.new("nan inf -inf")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::Float)
      tokens[0].value.should eq("nan")
      tokens[1].type.should eq(Awsm::Text::TokenType::Float)
      tokens[1].value.should eq("inf")
      tokens[2].type.should eq(Awsm::Text::TokenType::Float)
      tokens[2].value.should eq("-inf")
    end
  end

  describe "strings" do
    it "tokenizes simple strings" do
      lexer = Awsm::Text::Lexer.new("\"hello\" \"world\"")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::String)
      tokens[0].value.should eq("hello")
      tokens[1].type.should eq(Awsm::Text::TokenType::String)
      tokens[1].value.should eq("world")
    end

    it "tokenizes strings with escapes" do
      lexer = Awsm::Text::Lexer.new("\"hello\\nworld\" \"tab\\there\"")
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::String)
      tokens[0].value.should eq("hello\nworld")
      tokens[1].type.should eq(Awsm::Text::TokenType::String)
      tokens[1].value.should eq("tab\there")
    end
  end

  describe "comments" do
    it "skips line comments" do
      lexer = Awsm::Text::Lexer.new("module ;; this is a comment\nfunc")
      tokens = lexer.tokenize

      tokens.size.should eq(3) # module func EOF
      tokens[0].value.should eq("module")
      tokens[1].value.should eq("func")
    end

    it "skips block comments" do
      lexer = Awsm::Text::Lexer.new("module (; block comment ;) func")
      tokens = lexer.tokenize

      tokens.size.should eq(3) # module func EOF
      tokens[0].value.should eq("module")
      tokens[1].value.should eq("func")
    end

    it "skips nested block comments" do
      lexer = Awsm::Text::Lexer.new("module (; outer (; inner ;) outer ;) func")
      tokens = lexer.tokenize

      tokens.size.should eq(3) # module func EOF
      tokens[0].value.should eq("module")
      tokens[1].value.should eq("func")
    end
  end

  describe "complex examples" do
    it "tokenizes a simple module" do
      wat = "(module (func (result i32) (i32.const 42)))"
      lexer = Awsm::Text::Lexer.new(wat)
      tokens = lexer.tokenize

      tokens[0].type.should eq(Awsm::Text::TokenType::LParen)
      tokens[1].value.should eq("module")
      tokens[2].type.should eq(Awsm::Text::TokenType::LParen)
      tokens[3].value.should eq("func")
      tokens[4].type.should eq(Awsm::Text::TokenType::LParen)
      tokens[5].value.should eq("result")
      tokens[6].value.should eq("i32")
      tokens[7].type.should eq(Awsm::Text::TokenType::RParen)
    end
  end

  describe "location tracking" do
    it "tracks line and column correctly" do
      wat = "module\nfunc\n  i32"
      lexer = Awsm::Text::Lexer.new(wat)
      tokens = lexer.tokenize

      tokens[0].location.line.should eq(1)
      tokens[0].location.column.should eq(1)
      tokens[1].location.line.should eq(2)
      tokens[1].location.column.should eq(1)
      tokens[2].location.line.should eq(3)
      tokens[2].location.column.should eq(3)
    end
  end
end
