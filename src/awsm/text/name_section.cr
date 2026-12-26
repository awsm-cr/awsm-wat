module Awsm::Text
  # :nodoc:
  # Writes the contents of the custom section `name`.
  class NameSection
    @io = IO::Memory.new

    def empty? : Bool
      @io.empty?
    end

    def to_slice : Bytes
      @io.to_slice
    end

    # Adds subsection *number* with a single name.
    def name(number : Int32, name : String) : Nil
      subsection(number) { |io| write(io, name) }
    end

    # Adds subsection *number* with names by index, if there are any.
    def names(number : Int32, names : Hash(UInt32, String)) : Nil
      subsection(number) { |io| write(io, names) } unless names.empty?
    end

    # Adds subsection *number* with the names of what is in something else, by the index
    # of that.
    def nested(number : Int32, names : Hash(UInt32, Hash(UInt32, String))) : Nil
      names = names.reject { |_, inner| inner.empty? }
      return if names.empty?
      subsection(number) do |io|
        write(io, names.size)
        names.keys.sort!.each do |index|
          write(io, index)
          write(io, names[index])
        end
      end
    end

    private def subsection(number : Int32, & : IO ->) : Nil
      contents = IO::Memory.new
      yield contents
      @io.write_byte(number.to_u8)
      write(@io, contents.size)
      @io.write(contents.to_slice)
    end

    private def write(io : IO, names : Hash(UInt32, String)) : Nil
      write(io, names.size)
      names.keys.sort!.each do |index|
        write(io, index)
        write(io, names[index])
      end
    end

    private def write(io : IO, name : String) : Nil
      write(io, name.bytesize)
      io.write(name.to_slice)
    end

    # LEB128
    private def write(io : IO, number : Int) : Nil
      while number > 0x7f
        io.write_byte((number & 0x7f | 0x80).to_u8)
        number >>= 7
      end
      io.write_byte(number.to_u8)
    end
  end
end
