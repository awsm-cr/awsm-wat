module Awsm::Text
  # A position in source text. Lines and columns count from 1, columns in
  # bytes.
  record Location, line : Int32, column : Int32 do
    # Writes the position as `line:column`.
    def to_s(io : IO) : Nil
      io << line << ':' << column
    end
  end

  # Raised for text that is not a well-formed module or script.
  class ParserError < Error::ParseError
    # Where the problem is.
    getter location : Location

    def initialize(reason : String, @location : Location, filename : String? = nil)
      super("#{filename.try { |name| "#{name}:" }}#{@location}: #{reason}")
    end
  end
end
