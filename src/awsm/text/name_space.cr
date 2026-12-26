require "./token_stream"

module Awsm::Text
  # :nodoc:
  # Assigns indices to definitions of one kind and resolves references to them.
  class NameSpace
    # Number of definitions so far.
    getter size = 0_u32
    @indices = {} of String => UInt32
    @names = {} of UInt32 => String

    # *kind* is used in error messages.
    def initialize(@tokens : TokenStream, @kind : String)
    end

    # Adds a definition and returns its index.
    def define(binding : TokenStream::Binding) : UInt32
      binding.name.try { |name| @names[@size] = name }
      define(binding.id)
    end

    # Names of definitions by index: those from `(@name …)`, and with *ids* also the
    # identifiers of others.
    def names(ids : Bool) : Hash(UInt32, String)
      names = {} of UInt32 => String
      @indices.each { |id, index| names[index] = id } if ids
      names.merge!(@names)
    end

    # Adds a definition, named *id* if given, and returns its index.
    def define(id : Token? = nil) : UInt32
      if id && @indices.put_if_absent(id.text, @size) != @size
        @tokens.fail("duplicate #{@kind} #{id}", id)
      end
      @size.tap { @size += 1 }
    end

    # Adds *count* unnamed definitions.
    def skip(count : Int) : Nil
      @size += count
    end

    # Reads a reference if there is one.
    def index? : UInt32?
      index if @tokens.index?
    end

    # Reads a reference, either an identifier or a number. Numbers may refer to
    # definitions that do not exist, which is for validation to find.
    def index : UInt32
      return @tokens.u32 unless id = @tokens.id?
      @indices[id.text]? || @tokens.fail("unknown #{@kind} #{id}", id)
    end
  end

  # :nodoc:
  # The identifiers in scope throughout a module.
  class ModuleNames
    getter type : NameSpace
    getter func : NameSpace
    getter table : NameSpace
    getter memory : NameSpace
    getter global : NameSpace
    getter tag : NameSpace
    getter elem : NameSpace
    getter data : NameSpace

    # Field names of the struct types that have any.
    getter fields = {} of UInt32 => NameSpace

    # Types are looked up in *type* if the text around the module defines them.
    def initialize(@tokens : TokenStream, type : NameSpace? = nil)
      @type = type || NameSpace.new(@tokens, "type")
      @func = NameSpace.new(@tokens, "func")
      @table = NameSpace.new(@tokens, "table")
      @memory = NameSpace.new(@tokens, "memory")
      @global = NameSpace.new(@tokens, "global")
      @tag = NameSpace.new(@tokens, "tag")
      @elem = NameSpace.new(@tokens, "elem")
      @data = NameSpace.new(@tokens, "data")
      @no_fields = NameSpace.new(@tokens, "field")
    end

    # Starts naming the fields of the struct type at *type_index*.
    def define_fields(type_index : UInt32) : NameSpace
      @fields[type_index] = NameSpace.new(@tokens, "field")
    end

    # Field names of the type at *type_index*.
    def fields(type_index : UInt32) : NameSpace
      @fields[type_index]? || @no_fields
    end
  end
end
