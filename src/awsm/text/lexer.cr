# Tools for lexing, parsing, and printing WebAssembly Text (WAT) format.
#
# ```
# lexer = Awsm::Text::Lexer.new("(module)")
# tokens = lexer.tokenize
# ```
module Awsm::Text
  # Represents a location in the source file for error reporting and debugging.
  #
  # This structure tracks the line number, column number, and byte offset
  # of a token in the original source text. Used to provide meaningful
  # error messages when parsing fails.
  #
  # ## Example
  #
  # ```
  # loc = Awsm::Text::Location.new(10, 5, 123)
  # loc.to_s # => "line 10, column 5"
  # ```
  struct Location
    getter line : Int32
    getter column : Int32
    getter offset : Int32

    # Creates a new source `Location`.
    #
    # - `line`: 1-based line number in the source text.
    # - `column`: 1-based column number within the line.
    # - `offset`: 0-based character/byte offset from the start of the source.
    def initialize(@line, @column, @offset)
    end

    # Writes a human-readable representation of this location (e.g., `"line 10, column 5"`)
    # to the given `io` and returns `nil`.
    #
    # - `io`: Target `IO` stream to write the formatted location to.
    #
    # ```
    # loc = Awsm::Text::Location.new(10, 5, 123)
    # loc.to_s # => "line 10, column 5"
    # ```
    def to_s(io : IO)
      io << "line " << @line << ", column " << @column
    end
  end

  # Enumeration of all token types recognized by the WAT lexer.
  #
  # The WebAssembly text format uses a variety of token types to represent
  # different syntactic elements. This enum categorizes all possible token types.
  #
  # ## Example
  #
  # ```
  # token = Awsm::Text::Lexer.new("(module)").next_token
  # token.type == Awsm::Text::TokenType::LParen # => true
  # ```
  enum TokenType
    LParen     # Left parenthesis `(`
    RParen     # Right parenthesis `)`
    Keyword    # Keywords like `module`, `func`, `i32`, instruction names, etc.
    Identifier # Identifiers starting with `$`, e.g., `$name`, `$add`
    Integer    # Integer literals: `42`, `0xFF`, `-10`, `0x_FF_FF`
    Float      # Float literals: `3.14`, `0x1.5p+5`, `nan`, `inf`, `-inf`
    String     # String literals: `"hello"`, `"world\n"`
    EOF        # End of file marker
  end

  # Represents a single token produced by the lexer.
  #
  # A token consists of a type (e.g., keyword, integer), the actual text value,
  # and its location in the source file. Tokens are the basic building blocks
  # consumed by the parser.
  #
  # ## Example
  #
  # ```
  # loc = Awsm::Text::Location.new(1, 1, 0)
  # token = Awsm::Text::Token.new(Awsm::Text::TokenType::Keyword, "module", loc)
  # token.to_s # => "Keyword(\"module\")"
  # ```
  struct Token
    getter type : TokenType
    getter value : String
    getter location : Location

    # Creates a new `Token` with the specified `type`, lexeme `value`, and source `location`.
    #
    # - `type`: The `TokenType` categorizing this token.
    # - `value`: The raw or unescaped text content of the token.
    # - `location`: The `Location` in the source where the token starts.
    def initialize(@type, @value, @location)
    end

    # Writes a human-readable representation of this token (e.g., `Keyword("module")`)
    # to the given `io` and returns `nil`.
    #
    # - `io`: Target `IO` stream to write the formatted token to.
    #
    # ```
    # loc = Awsm::Text::Location.new(1, 1, 0)
    # token = Awsm::Text::Token.new(Awsm::Text::TokenType::Keyword, "module", loc)
    # token.to_s # => "Keyword(\"module\")"
    # ```
    def to_s(io : IO)
      io << @type << "(\"" << @value << "\")"
    end
  end

  # Lexical analyzer (tokenizer) for WebAssembly Text (WAT) format.
  #
  # The `Lexer` class performs lexical analysis on WAT source code, converting
  # raw text into a stream of tokens. It handles:
  #
  # - S-expression delimiters (parentheses)
  # - Keywords (module, func, i32, etc.)
  # - Identifiers (starting with `$`)
  # - Numeric literals (integers and floats, including hex notation)
  # - String literals with escape sequences
  # - Comments (line comments `;;` and block comments `(; ... ;)`)
  # - Whitespace (automatically skipped)
  #
  # ## Example
  #
  # ```
  # source = "(module (func $add (param i32 i32) (result i32) i32.add))"
  # lexer = Awsm::Text::Lexer.new(source)
  #
  # # Get tokens one at a time
  # token = lexer.next_token
  # puts token # => LParen("(")
  #
  # # Or tokenize all at once
  # tokens = lexer.tokenize
  # ```
  #
  # ## WAT Syntax Elements
  #
  # The lexer recognizes these syntactic elements:
  #
  # - **Parentheses**: `(` and `)` for S-expressions
  # - **Keywords**: Built-in identifiers like `module`, `func`, instruction names
  # - **Identifiers**: User-defined names starting with `$` (e.g., `$add`)
  # - **Integers**: Decimal (`42`, `-10`) or hex (`0xFF`, `0x_FF`)
  # - **Floats**: Decimal (`3.14`), hex (`0x1.5p+5`), or special (`nan`, `inf`)
  # - **Strings**: Quoted strings with escape sequences (`"hello\n"`)
  # - **Comments**: Line (`;; comment`) or block (`(; comment ;)`) with nesting support
  #
  # ## Number Format
  #
  # Numbers can use underscores for readability:
  # - `1_000_000` (decimal integer)
  # - `0xFF_FF_FF` (hex integer)
  # - `3.141_592` (decimal float)
  #
  # ## String Escapes
  #
  # Supported escape sequences in strings:
  # - `\t`, `\n`, `\r` - Standard escapes
  # - `\"`, `\'`, `\\` - Quote and backslash
  # - `\XX` - Hex byte (e.g., `\0A` for newline)
  # - `\u{...}` - Unicode codepoint (e.g., `\u{1F4A9}`)
  class Lexer
    getter source : String
    @bytes : Bytes
    @ascii : Bool
    @len : Int32
    @pos : Int32
    @line : Int32
    @column : Int32
    @current_char : Char?

    # Creates a new lexer positioned at the start of the given WAT `source` string.
    #
    # - `source`: The WAT source text to tokenize.
    #
    # ```
    # source = "(module)"
    # lexer = Awsm::Text::Lexer.new(source)
    # ```
    def initialize(@source : String)
      @bytes = @source.to_slice
      @ascii = @source.ascii_only?
      @len = @ascii ? @bytes.size : @source.size
      @pos = 0
      @line = 1
      @column = 1
      @current_char = @len > 0 ? (@ascii ? @bytes.unsafe_fetch(0).unsafe_chr : @source[0]) : nil
    end

    # Returns the unconsumed portion of the source string from the current
    # lexer position through the end, or an empty `String` if at EOF.
    def remaining_source : String
      if @pos < @len
        @source[@pos..]
      else
        ""
      end
    end

    # Get current location
    @[AlwaysInline]
    private def current_location : Location
      Location.new(@line, @column, @pos)
    end

    # Advance to next character (O(1) byte load for ASCII)
    @[AlwaysInline]
    private def advance : Nil
      if @current_char == '\n'
        @line += 1
        @column = 1
      else
        @column += 1
      end

      @pos += 1
      @current_char = if @pos < @len
                        @ascii ? @bytes.unsafe_fetch(@pos).unsafe_chr : @source[@pos]
                      else
                        nil
                      end
    end

    # Peek at next character without advancing (O(1) byte load for ASCII)
    @[AlwaysInline]
    private def peek(offset : Int32 = 1) : Char?
      peek_pos = @pos + offset
      if peek_pos < @len
        @ascii ? @bytes.unsafe_fetch(peek_pos).unsafe_chr : @source[peek_pos]
      else
        nil
      end
    end

    # Skip whitespace
    private def skip_whitespace : Nil
      while c = @current_char
        if c.whitespace?
          advance
        else
          break
        end
      end
    end

    # Skip line comment (;; ...)
    private def skip_line_comment : Nil
      # Skip ;;
      advance
      advance

      # Skip until newline or EOF
      while c = @current_char
        break if c == '\n'
        advance
      end
    end

    # Skip block comment (;; ... ;)
    private def skip_block_comment : Nil
      # Skip (;
      advance
      advance

      # Track nesting level for nested block comments
      depth = 1

      while depth > 0
        c = @current_char
        raise "Unexpected EOF in block comment" unless c

        if c == '(' && peek == ';'
          depth += 1
          advance
          advance
        elsif c == ';' && peek == ')'
          depth -= 1
          advance
          advance
        else
          advance
        end
      end
    end

    # Skip whitespace and comments
    private def skip_whitespace_and_comments : Nil
      loop do
        skip_whitespace

        c = @current_char
        return unless c

        # Line comment: ;;
        if c == ';' && peek == ';'
          skip_line_comment
          # Block comment: (;
        elsif c == '(' && peek == ';'
          skip_block_comment
        else
          return
        end
      end
    end

    private IDENT_BYTES = begin
      tbl = StaticArray(Bool, 256).new(false)
      (0x30..0x39).each { |b| tbl[b] = true } # 0-9
      (0x41..0x5A).each { |b| tbl[b] = true } # A-Z
      (0x61..0x7A).each { |b| tbl[b] = true } # a-z
      tbl['_'.ord] = true
      tbl['.'.ord] = true
      tbl['$'.ord] = true
      tbl['-'.ord] = true
      tbl[':'.ord] = true
      tbl['+'.ord] = true
      tbl
    end

    # Read identifier ($name or keyword)
    # Also handles special WAST syntax like nan:canonical, nan:arithmetic
    # and WAT memarg syntax like offset=0, align=1
    private def read_identifier : String
      if @ascii
        start_pos = @pos
        while @pos < @len && IDENT_BYTES.unsafe_fetch(@bytes.unsafe_fetch(@pos))
          @pos += 1
          @column += 1
        end
        if @pos < @len && @bytes.unsafe_fetch(@pos) == 0x3D_u8 && @pos > start_pos # '='
          @pos += 1
          @column += 1
          while @pos < @len
            b = @bytes.unsafe_fetch(@pos)
            break unless (b >= 0x30_u8 && b <= 0x39_u8) || (b >= 0x61_u8 && b <= 0x7A_u8) || (b >= 0x41_u8 && b <= 0x5A_u8) || b == 0x5F_u8
            @pos += 1
            @column += 1
          end
        end
        @current_char = @pos < @len ? @bytes.unsafe_fetch(@pos).unsafe_chr : nil
        return @source.byte_slice(start_pos, @pos - start_pos)
      end

      start_pos = @pos

      # Identifiers can start with $ or alphanumeric/special chars
      # The ':' is included to support WAST nan:canonical, nan:arithmetic syntax
      # The '+' is included to support WAST +nan:0xNNNNNN syntax
      while c = @current_char
        break unless c.alphanumeric? || c == '_' || c == '.' || c == '$' || c == '-' || c == ':' || c == '+'
        advance
      end

      # Handle WAT memarg syntax: keyword followed by = and number (e.g., offset=0, align=1)
      if @current_char == '=' && @pos > start_pos
        advance # consume '='
        # Read the following number (may be hex)
        while c = @current_char
          break unless c.alphanumeric? || c == '_' || c == 'x' || c == 'X'
          advance
        end
      end

      @source[start_pos...@pos]
    end

    # Read integer (decimal, hex, or negative)
    private def read_integer : String
      start_pos = @pos
      loc = current_location

      # Handle sign
      if @current_char == '-' || @current_char == '+'
        advance
      end

      # Handle hex (0x...)
      if @current_char == '0' && (peek == 'x' || peek == 'X')
        advance # 0
        advance # x
        while c = @current_char
          break unless c.hex? || c == '_'
          advance
        end
      else
        # Decimal
        while c = @current_char
          break unless c.ascii_number? || c == '_'
          advance
        end
      end

      @source[start_pos...@pos]
    end

    # Read float
    private def read_float : String
      start_pos = @pos
      loc = current_location

      # Handle sign
      if @current_char == '-' || @current_char == '+'
        advance
      end

      # Check for special values
      if @current_char == 'n' && peek == 'a' && peek(2) == 'n'
        advance
        advance
        advance
        return @source[start_pos...@pos]
      end

      if @current_char == 'i' && peek == 'n' && peek(2) == 'f'
        advance
        advance
        advance
        return @source[start_pos...@pos]
      end

      # Handle hex float (0x1.5p+5)
      if @current_char == '0' && (peek == 'x' || peek == 'X')
        advance # 0
        advance # x
        # Hex significand
        while c = @current_char
          break unless c.hex? || c == '_' || c == '.'
          advance
        end
        # Exponent (p or P)
        if @current_char == 'p' || @current_char == 'P'
          advance
          advance if @current_char == '+' || @current_char == '-'
          while c = @current_char
            break unless c.ascii_number? || c == '_'
            advance
          end
        end
      else
        # Decimal float
        while c = @current_char
          break unless c.ascii_number? || c == '_' || c == '.'
          advance
        end
        # Exponent (e or E)
        if @current_char == 'e' || @current_char == 'E'
          advance
          advance if @current_char == '+' || @current_char == '-'
          while c = @current_char
            break unless c.ascii_number? || c == '_'
            advance
          end
        end
      end

      @source[start_pos...@pos]
    end

    # Read string
    private def read_string : String
      loc = current_location
      result = String::Builder.new

      # Skip opening quote
      advance

      while c = @current_char
        raise "Unexpected EOF in string at #{loc}" unless c

        if c == '"'
          advance
          return result.to_s
        elsif c == '\\'
          advance
          escape = @current_char
          raise "Unexpected EOF in string escape at #{loc}" unless escape

          case escape
          when 't'  then result << '\t'
          when 'n'  then result << '\n'
          when 'r'  then result << '\r'
          when '"'  then result << '"'
          when '\'' then result << '\''
          when '\\' then result << '\\'
          when 'u'
            # Unicode escape: \u{...}
            advance
            raise "Expected '{' after \\u at #{loc}" unless @current_char == '{'
            advance
            hex_digits = String::Builder.new
            while @current_char && @current_char != '}'
              hex_digits << @current_char.not_nil!
              advance
            end
            raise "Expected '}' after unicode escape at #{loc}" unless @current_char == '}'
            codepoint = hex_digits.to_s.to_i(16)
            result << codepoint.chr
          else
            # Hex escape: \XX
            if escape.hex?
              hex_digit1 = escape
              advance
              hex_digit2 = @current_char
              raise "Expected second hex digit in escape at #{loc}" unless hex_digit2 && hex_digit2.hex?
              byte_value = "#{hex_digit1}#{hex_digit2}".to_i(16)
              result << byte_value.chr
            else
              raise "Unknown escape sequence \\#{escape} at #{loc}"
            end
          end
          advance
        else
          result << c
          advance
        end
      end

      raise "Unexpected EOF in string at #{loc}"
    end

    # Returns the next `Token` from the source.
    #
    # This method advances the lexer position and returns the next token found
    # in the source. Whitespace and comments are automatically skipped.
    #
    # Returns a `Token` with `TokenType::EOF` when the end of the source is reached.
    #
    # ## Example
    #
    # ```
    # lexer = Awsm::Text::Lexer.new("(module)")
    # lexer.next_token # => LParen("(")
    # lexer.next_token # => Keyword("module")
    # lexer.next_token # => RParen(")")
    # lexer.next_token # => EOF("")
    # ```
    def next_token : Token
      skip_whitespace_and_comments

      c = @current_char
      loc = current_location

      # EOF
      return Token.new(TokenType::EOF, "", loc) unless c

      # Left paren
      if c == '('
        advance
        return Token.new(TokenType::LParen, "(", loc)
      end

      # Right paren
      if c == ')'
        advance
        return Token.new(TokenType::RParen, ")", loc)
      end

      # String
      if c == '"'
        value = read_string
        return Token.new(TokenType::String, value, loc)
      end

      # Special float values (nan, inf, -inf, +inf)
      # Also handle WAST-specific nan:canonical and nan:arithmetic
      if c == 'n' && peek == 'a' && peek(2) == 'n'
        # Check if it's nan:canonical or nan:arithmetic (WAST syntax)
        if peek(3) == ':'
          value = read_identifier
          return Token.new(TokenType::Keyword, value, loc)
        end
        value = read_float
        return Token.new(TokenType::Float, value, loc)
      end

      if c == 'i' && peek == 'n' && peek(2) == 'f'
        value = read_float
        return Token.new(TokenType::Float, value, loc)
      end

      # Check for signed special floats (-inf, +inf, -nan, +nan)
      if (c == '-' || c == '+') && peek == 'i' && peek(2) == 'n' && peek(3) == 'f'
        value = read_float
        return Token.new(TokenType::Float, value, loc)
      end

      # Check for signed NaN (-nan, +nan, or with payload like -nan:0x200000)
      if (c == '-' || c == '+') && peek == 'n' && peek(2) == 'a' && peek(3) == 'n'
        sign = c
        # Check if it's nan:canonical, nan:arithmetic, or nan:0xNNNNN (WAST syntax)
        # peek(4) is the char after "nan" (sign is at pos 0)
        if peek(4) == ':'
          value = read_identifier # reads -nan:... or +nan:... as one token
          return Token.new(TokenType::Keyword, value, loc)
        end
        value = read_float # reads -nan or +nan
        return Token.new(TokenType::Float, value, loc)
      end

      # Number (integer or float)
      # Float if it contains '.', 'e', 'E' (decimal only), 'p', 'P' (hex only)
      if c.ascii_number? || c == '-' || c == '+'
        # Peek ahead to determine if it's a float
        is_float = false
        is_hex = false
        temp_pos = @pos

        # Skip sign if present
        if @source[temp_pos]? == '-' || @source[temp_pos]? == '+'
          temp_pos += 1
        end

        # Check if it's hex
        if @source[temp_pos]? == '0' && (@source[temp_pos + 1]? == 'x' || @source[temp_pos + 1]? == 'X')
          is_hex = true
          temp_pos += 2
        end

        # Look ahead for float indicators
        while temp_pos < @source.size
          temp_c = @source[temp_pos]
          if temp_c == '.'
            is_float = true
            break
          elsif is_hex && (temp_c == 'p' || temp_c == 'P')
            # Hex float exponent marker
            is_float = true
            break
          elsif !is_hex && (temp_c == 'e' || temp_c == 'E')
            # Decimal float exponent marker (not valid for hex)
            is_float = true
            break
          end
          break unless temp_c.ascii_number? || temp_c == '_' || temp_c == 'x' || temp_c == 'X' || temp_c.hex?
          temp_pos += 1
        end

        if is_float
          value = read_float
          return Token.new(TokenType::Float, value, loc)
        else
          value = read_integer
          return Token.new(TokenType::Integer, value, loc)
        end
      end

      # Identifier or keyword
      if c.alphanumeric? || c == '$' || c == '_'
        value = read_identifier
        # Identifiers starting with $ are identifiers, others are keywords
        token_type = value.starts_with?('$') ? TokenType::Identifier : TokenType::Keyword
        return Token.new(token_type, value, loc)
      end

      raise "Unexpected character '#{c}' at #{loc}"
    end

    # Peeks at and returns the next `Token` without consuming it.
    #
    # This method returns the next token that would be returned by `next_token`,
    # but does not advance the lexer position. The lexer state is saved and
    # restored after peeking.
    #
    # ## Example
    #
    # ```
    # lexer = Awsm::Text::Lexer.new("(module)")
    # lexer.peek_token # => LParen("(")
    # lexer.next_token # => LParen("(") # Same token
    # lexer.next_token # => Keyword("module")
    # ```
    def peek_token : Token
      # Save state
      saved_pos = @pos
      saved_line = @line
      saved_column = @column
      saved_char = @current_char

      # Get next token
      token = next_token

      # Restore state
      @pos = saved_pos
      @line = saved_line
      @column = saved_column
      @current_char = saved_char

      token
    end

    # Tokenizes the entire source into an `Array(Token)`.
    #
    # Repeatedly calls `next_token` until EOF is reached and returns all tokens,
    # including the trailing `TokenType::EOF` token.
    #
    # ## Example
    #
    # ```
    # lexer = Awsm::Text::Lexer.new("(module)")
    # tokens = lexer.tokenize
    # tokens.size # => 4 # LParen, Keyword, RParen, EOF
    # ```
    def tokenize : Array(Token)
      tokens = Array(Token).new(Math.max(@len // 4, 16))
      loop do
        token = next_token
        tokens << token
        break if token.type.eof?
      end
      tokens
    end
  end

  # Exception raised when lexical analysis fails.
  #
  # This exception represents errors encountered during tokenization,
  # such as unterminated strings, invalid escape sequences, or unexpected
  # characters.
  #
  # ## Example
  #
  # ```
  # raise Awsm::Text::LexerError.new("Unexpected character at line 1, column 1")
  # ```
  class LexerError < Exception
  end
end
