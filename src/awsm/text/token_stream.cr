require "./lexer"
require "./literals"

module Awsm::Text
  # Reads through the tokens of a source text, with any amount of lookahead.
  #
  # ```
  # tokens = Awsm::Text::TokenStream.new("(memory 1)")
  # tokens.open?("memory") # => true
  # tokens.u64             # => 1
  # tokens.close
  # ```
  class TokenStream
    # What a definition is called: by the identifier that refers to it, and by the
    # name that `(@name …)` gives it.
    record Binding, id : Token? = nil, name : String? = nil

    # Index of the current token. Can be set to go back to it.
    property position = 0

    @lexer : Lexer
    @tokens : Array(Token)

    # Tokenizes *source*. Raises `ParserError` if it contains an illegal token.
    # *annotations* are the names of those that get tokens. For core modules these
    # should be `Lexer::CORE_ANNOTATIONS`.
    def initialize(source : String, filename : String? = nil, *, annotations : Enumerable(String) = {"custom"})
      @lexer = Lexer.new(source, filename, annotations: annotations)
      @tokens = @lexer.tokenize
    end

    # The token *ahead* of the current one.
    def peek(ahead : Int32 = 0) : Token
      @tokens[Math.min(@position + ahead, @tokens.size - 1)]
    end

    # Returns the current token and advances past it.
    def next : Token
      peek.tap { @position += 1 }
    end

    # Where *token* is in the source.
    def location(token : Token = peek) : Location
      @lexer.location(token.offset)
    end

    # Raises a `ParserError` pointing at *token*.
    def fail(reason : String, token : Token = peek) : NoReturn
      @lexer.fail(reason, token.offset)
    end

    # Raises a `ParserError` about *token* not being allowed where it is.
    def unexpected(token : Token = peek) : NoReturn
      fail("unexpected token #{token}", token)
    end

    # Whether the current token is a closing parenthesis.
    def closing? : Bool
      peek.kind.right_paren?
    end

    # Whether an expression starting with *keyword* follows.
    def opening?(keyword : String) : Bool
      peek.kind.left_paren? && peek(1).atom?(keyword)
    end

    # Advances past the start of an expression if it starts with *keyword*.
    def open?(keyword : String) : Bool
      return false unless opening?(keyword)
      @position += 2
      true
    end

    # Advances past an opening parenthesis and *keyword*.
    def open(keyword : String) : Nil
      open?(keyword) || unexpected
    end

    # Advances past a closing parenthesis.
    def close : Nil
      closing? ? (@position += 1) : unexpected
    end

    # Advances past *keyword* if it is next.
    def keyword?(keyword : String) : Bool
      return false unless peek.atom?(keyword)
      @position += 1
      true
    end

    # Reads any keyword.
    def keyword : String
      peek.kind.atom? ? self.next.text : unexpected
    end

    # Reads any keyword, as a token to report problems with. An identifier or a
    # string with the same text is something else.
    def keyword_token : Token
      peek.kind.atom? ? self.next : unexpected
    end

    # Reads an identifier if there is one.
    def id? : Token?
      self.next if peek.kind.id?
    end

    # Reads what a definition is called, if anything.
    def binding : Binding
      id = id?
      return Binding.new(id) unless annotation?("name")
      Binding.new(id, annotated_name)
    end

    # Whether the annotation *name* follows.
    def annotation?(name : String) : Bool
      peek.kind.annotation? && peek.text == name
    end

    # Reads the `(@name …)` that follows.
    def annotated_name : String
      self.next
      name.tap { close }
    end

    # Reads a string of arbitrary bytes.
    def string : String
      peek.kind.string? ? self.next.text : unexpected
    end

    # Reads and concatenates all strings that follow.
    def strings : Bytes
      io = IO::Memory.new
      while peek.kind.string?
        io << self.next.text
      end
      io.to_slice
    end

    # Reads a string that has to be UTF-8.
    def name : String
      token = peek
      string.tap { |name| fail("malformed UTF-8 encoding", token) unless name.valid_encoding? }
    end

    # Whether the token *ahead* of the current one is a definition's name or
    # number.
    def index?(ahead : Int32 = 0) : Bool
      peek(ahead).kind.id? || number?(ahead)
    end

    # Whether the token *ahead* of the current one starts like an unsigned
    # integer.
    def number?(ahead : Int32 = 0) : Bool
      token = peek(ahead)
      token.kind.atom? && token.text[0].ascii_number?
    end

    # Reads an unsigned integer below `2 ** 64`.
    def u64 : UInt64
      number? ? literal(self.next.text) { |text| Literals.unsigned?(text) } : unexpected
    end

    # Reads an unsigned integer below `2 ** 32`.
    def u32 : UInt32
      token = peek
      value = u64
      fail("constant out of range", token) if value > UInt32::MAX
      value.to_u32
    end

    # Reads an integer literal of *bits* bits as its two's complement
    # representation.
    def integer(bits : Int32) : UInt64
      literal(keyword) { |text| Literals.integer?(text, bits) }
    end

    # Reads a 32-bit float literal.
    def f32 : Float32
      literal(keyword) { |text| Literals.float32?(text) }
    end

    # Reads a 64-bit float literal.
    def f64 : Float64
      literal(keyword) { |text| Literals.float64?(text) }
    end

    # Converts the *text* of the token just read. Raises if the block returns
    # `nil`.
    private def literal(text : String, & : String -> T?) : T forall T
      value = yield text
      return value unless value.nil?
      fail("malformed or out of range constant #{text}", @tokens[@position - 1])
    end
  end
end
