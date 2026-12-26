require "./token_stream"

module Awsm::Text
  # :nodoc:
  # The labels of the blocks around the current instruction.
  class LabelScope
    # Identifiers of blocks, by their number in the function.
    getter ids = {} of UInt32 => String
    # The same for names from `(@name …)`.
    getter names = {} of UInt32 => String

    @blocks = 0_u32
    @labels = [] of String?
    # Positions of each name in `@labels`, innermost last.
    @positions = {} of String => Array(Int32)

    def initialize(@tokens : TokenStream)
    end

    # Enters a block, whose label hides outer ones of the same name.
    def push(binding : TokenStream::Binding) : Nil
      id = binding.id
      if @labels.size >= AST::Module::MAX_BLOCK_DEPTH
        @tokens.fail("blocks are nested more than #{AST::Module::MAX_BLOCK_DEPTH} deep")
      end
      name = id.try(&.text)
      if name
        (@positions[name] ||= [] of Int32) << @labels.size
        @ids[@blocks] = name
      end
      binding.name.try { |given| @names[@blocks] = given }
      @blocks += 1
      @labels << name
    end

    # Leaves the innermost block.
    def pop : Nil
      @labels.pop.try { |name| @positions[name].pop }
    end

    # Starts another function.
    def restart : Nil
      @blocks = 0_u32
      @ids.clear
      @names.clear
    end

    def clear : Nil
      @labels.clear
      @positions.clear
    end

    # Reads a reference to a label if there is one.
    def index? : UInt32?
      index if @tokens.index?
    end

    # Reads a reference to a label and returns how many blocks out it is.
    def index : UInt32
      return @tokens.u32 unless id = @tokens.id?
      position = @positions[id.text]?.try(&.last?) || @tokens.fail("unknown label #{id}", id)
      (@labels.size - 1 - position).to_u32
    end
  end
end
