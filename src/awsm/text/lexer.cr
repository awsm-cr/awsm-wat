require "string_pool"
require "./error"

module Awsm::Text
  # What a `Token` is.
  enum TokenKind : UInt8
    # `(`
    LeftParen
    # `)`
    RightParen
    # An identifier such as `$name` or `$"any name"`. The text excludes the `$`.
    Id
    # A string literal. The text is its decoded value, which need not be UTF-8.
    String
    # A keyword or number.
    Atom
    # Start of an annotation the parser handles, such as `(@custom`. The text
    # is the annotation's name.
    Annotation
    # The end of the source.
    EndOfFile
  end

  # A lexical element, and the byte offset at which it starts.
  record Token, kind : TokenKind, text : String, offset : Int32 do
    # Whether this is the keyword or number spelled *text*.
    def atom?(text : String) : Bool
      kind.atom? && self.text == text
    end

    # The token as it could appear in an error message.
    def to_s(io : IO) : Nil
      case kind
      in .left_paren?  then io << '('
      in .right_paren? then io << ')'
      in .id?          then io << '$' << text
      in .string?      then text.scrub.inspect(io)
      in .atom?        then io << text
      in .annotation?  then io << "(@" << text
      in .end_of_file? then io << "end of file"
      end
    end
  end

  # Splits WebAssembly text into tokens, dropping white space, comments and
  # annotations that nobody asked for.
  #
  # ```
  # Awsm::Text::Lexer.new("(func $f)").tokenize.map(&.to_s) # => ["(", "func", "$f", ")", "end of file"]
  # ```
  class Lexer
    # All annotations that have a meaning in core modules.
    CORE_ANNOTATIONS = {"custom", "name", "metadata.code.branch_hint"}

    @bytes : Bytes
    @position = 0
    @pool = StringPool.new
    # Offsets at which lines start, found when first needed.
    @lines : Array(Int32)?

    @annotations : Array(String)

    # Returns tokens for the *annotations* with these names, and ignores others.
    # Raises `ParserError` if *source* is not UTF-8.
    def initialize(@source : String, @filename : String? = nil, *, annotations : Enumerable(String) = {"custom"})
      @annotations = annotations.to_a
      @work = Work.current?
      @bytes = @source.to_slice
      unless @source.valid_encoding?
        reader = Char::Reader.new(@source)
        while reader.has_next? && !reader.error
          reader.next_char
        end
        @position = reader.pos
        fail("malformed UTF-8 encoding")
      end
    end

    # All tokens, the last of which is an `EndOfFile`.
    def tokenize : Array(Token)
      tokens = [] of Token
      loop do
        tokens << (token = next_token)
        return tokens if token.kind.end_of_file?
      end
    end

    # Line and column of the byte at *offset*.
    def location(offset : Int32) : Location
      lines = @lines ||= begin
        starts = [0]
        @bytes.each_with_index { |byte, index| starts << index + 1 if byte === '\n' }
        starts
      end
      line = lines.bsearch_index { |start| start > offset } || lines.size
      Location.new(line, offset - lines[line - 1] + 1)
    end

    # Raises a `ParserError` pointing at *offset*.
    def fail(reason : String, offset : Int32 = @position) : NoReturn
      raise ParserError.new(reason, location(offset), @filename)
    end

    # The next token. Returns `EndOfFile` tokens once the source is exhausted.
    def next_token : Token
      loop do
        token = scan
        return token unless token.kind.annotation? && !@annotations.includes?(token.text)
        skip_annotation(token.offset)
      end
    end

    # Annotations may contain any tokens, as long as parentheses are balanced.
    private def skip_annotation(start : Int32) : Nil
      depth = 1
      while depth > 0
        case scan(in_annotation: true).kind
        when .left_paren?  then depth += 1
        when .right_paren? then depth -= 1
        when .end_of_file? then fail("unclosed annotation", start)
        end
      end
    end

    private def scan(in_annotation = false) : Token
      @work.try(&.spend(1))
      skip_space
      start = @position
      case char = peek
      when nil
        Token.new(:end_of_file, "", start)
      when '('
        @position += 1
        return Token.new(:left_paren, "", start) if in_annotation || peek != '@'
        @position += 1
        Token.new(:annotation, annotation_name, start)
      when ')'
        @position += 1
        Token.new(:right_paren, "", start)
      when ',', ';', '[', ']', '{', '}'
        fail("unexpected token #{char}") unless in_annotation
        @position += 1
        Token.new(:atom, char.to_s, start)
      else
        scan_word(start, in_annotation)
      end
    end

    # Characters and strings that are not separated form a single token, even
    # though only a few combinations of them are meaningful.
    private def scan_word(start : Int32, in_annotation : Bool) : Token
      string = nil
      strings = 0
      name_size = 0
      while char = peek
        if char == '"'
          string = scan_string
          strings += 1
        elsif id_char?(char)
          @position += 1
          name_size += 1
        else
          break
        end
      end
      fail("illegal character") if @position == start

      if string.nil?
        return Token.new(:atom, @pool.get(@bytes[start...@position]), start) unless @bytes[start] === '$'
        fail("empty identifier", start) if name_size == 1
        return Token.new(:id, @pool.get(@bytes[start + 1...@position]), start)
      elsif strings == 1 && name_size == 0
        return Token.new(:string, string, start)
      elsif strings == 1 && name_size == 1 && @bytes[start] === '$'
        fail("empty identifier", start) if string.empty?
        fail("malformed UTF-8 encoding", start) unless string.valid_encoding?
        return Token.new(:id, string, start)
      end
      fail("unexpected token #{String.new(@bytes[start...@position])}", start) unless in_annotation
      Token.new(:atom, "", start)
    end

    private def annotation_name : String
      start = @position
      if peek == '"'
        name = scan_string
        fail("malformed UTF-8 encoding", start) unless name.valid_encoding?
      else
        while (char = peek) && id_char?(char)
          @position += 1
        end
        name = @pool.get(@bytes[start...@position])
      end
      fail("empty annotation id", start) if name.empty?
      name
    end

    # Reads a string literal and returns its value.
    private def scan_string : String
      start = @position
      @position += 1
      first = @position
      escaped = false
      while char = peek
        case char
        when '"'
          raw = @bytes[first...@position]
          @position += 1
          return escaped ? unescape(raw, first) : String.new(raw)
        when '\\'
          escaped = true
          @position += 1
        when '\n', '\r'
          break
        when '\0'..'\u{1f}', '\u{7f}'
          fail("illegal control character")
        end
        @position += 1
      end
      fail("unclosed string", start)
    end

    private def unescape(raw : Bytes, offset : Int32) : String
      String.build(raw.size) do |io|
        index = 0
        while index < raw.size
          byte = raw[index]
          index += 1
          next io.write_byte(byte) unless byte === '\\'
          escape = raw[index].unsafe_chr
          index += 1
          case escape
          when 't'             then io << '\t'
          when 'n'             then io << '\n'
          when 'r'             then io << '\r'
          when '"', '\'', '\\' then io << escape
          when 'u'
            size = raw[index..].index('}'.ord.to_u8) || fail("illegal escape", offset + index)
            io << code_point(raw[index, size], offset + index)
            index += size + 1
          else
            high = escape.to_i?(16)
            low = raw[index]?.try(&.unsafe_chr.to_i?(16))
            fail("illegal escape", offset + index) unless high && low
            io.write_byte((high << 4 | low).to_u8)
            index += 1
          end
        end
      end
    end

    # The character denoted by the `{hex` of a `\u{hex}` escape.
    private def code_point(digits : Bytes, offset : Int32) : Char
      fail("illegal escape", offset) unless digits[0]? === '{'
      value = Literals.unsigned?("0x#{String.new(digits[1..])}") || fail("malformed UTF-8 codepoint", offset)
      fail("malformed UTF-8 codepoint", offset) if value > Char::MAX_CODEPOINT || 0xd800 <= value <= 0xdfff
      value.to_i.unsafe_chr
    end

    private def skip_space : Nil
      while char = peek
        case char
        when ' ', '\t', '\n', '\r' then @position += 1
        when ';'
          return unless peek(1) == ';'
          while (char = peek) && char != '\n' && char != '\r'
            @position += 1
          end
        when '('
          return unless peek(1) == ';'
          skip_block_comment
        else
          return
        end
      end
    end

    private def skip_block_comment : Nil
      start = @position
      depth = 0
      while char = peek
        if char == '(' && peek(1) == ';'
          depth += 1
          @position += 2
        elsif char == ';' && peek(1) == ')'
          depth -= 1
          @position += 2
          return if depth == 0
        else
          @position += 1
        end
      end
      fail("unclosed comment", start)
    end

    # The byte *ahead* of the current position. Bytes of multi-byte
    # characters come out as characters that no token consists of.
    private def peek(ahead : Int32 = 0) : Char?
      @bytes[@position + ahead]?.try(&.unsafe_chr)
    end

    private def id_char?(char : Char) : Bool
      case char
      when 'a'..'z', 'A'..'Z', '0'..'9', '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '/',
           ':', '<', '=', '>', '?', '@', '\\', '^', '_', '`', '|', '~'
        true
      else
        false
      end
    end
  end
end
