require "./name_space"

module Awsm::Text
  # :nodoc:
  # Parses types and type definitions.
  class TypeParser
    private alias Type = Types::ValueType

    # Types that are spelled as one word.
    private NAMED_TYPES = begin
      types = {"i32" => Type::I32, "i64" => Type::I64, "f32" => Type::F32, "f64" => Type::F64, "v128" => Type::V128}
      Types::AbstractHeapType.each { |type| types[type.shorthand] = Type.ref(type) }
      types
    end

    # Names and types of the parameters or locals of a function.
    alias Locals = Array({TokenStream::Binding, Types::ValueType})

    def initialize(@tokens : TokenStream, @names : ModuleNames, @types : Types::TypeSection)
    end

    def value_type : Types::ValueType
      value_type? || @tokens.unexpected
    end

    private def value_type? : Types::ValueType?
      if @tokens.opening?("ref")
        @tokens.open("ref")
        nullable = @tokens.keyword?("null")
        type = heap_type
        @tokens.close
        Type.ref(type, nullable)
      elsif @tokens.open?("shared")
        # `(shared anyref)` is short for `(ref null (shared any))`.
        type = NAMED_TYPES[@tokens.peek.text]?.try(&.ref_type) || @tokens.unexpected
        @tokens.next
        @tokens.close
        Type.ref(type.heap_type.abstract_type.not_nil!, sharedness: Types::Sharedness::Shared)
      elsif @tokens.peek.kind.atom? && (type = NAMED_TYPES[@tokens.peek.text]?)
        @tokens.next
        type
      end
    end

    # Reads a reference type if one follows.
    def ref_type? : Types::ValueType?
      position = @tokens.position
      type = value_type?
      return type if type && type.reference?
      @tokens.position = position
      nil
    end

    def ref_type : Types::ValueType
      ref_type? || @tokens.unexpected
    end

    def heap_type : Types::HeapType
      if @tokens.open?("shared")
        type = abstract_type? || @tokens.unexpected
        @tokens.close
        Types::HeapType.abstract(type, :shared)
      elsif type = abstract_type?
        Types::HeapType.abstract(type)
      else
        Types::HeapType.concrete(@names.type.index)
      end
    end

    private def abstract_type? : Types::AbstractHeapType?
      token = @tokens.peek
      return unless token.kind.atom? && (type = Types::AbstractHeapType.from_wat(token.text))
      @tokens.next
      type
    end

    # Reads a type that may be wrapped in `(mut …)`.
    private def mutable(& : -> T) : {T, Bool} forall T
      return {yield, false} unless @tokens.open?("mut")
      type = yield
      @tokens.close
      {type, true}
    end

    # The proposal writes `(shared (mut i32))` for a mutable shared global, but its
    # tests and other tools `(shared mut i32)`. Both are accepted, also for
    # `thread_local`.
    def global_type : Types::GlobalType
      shared = global_share?
      return Types::GlobalType.new(*mutable { value_type }) if shared.nil?
      if @tokens.keyword?("mut")
        type, mutable = value_type, true
      else
        type, mutable = mutable { value_type }
      end
      @tokens.close
      Types::GlobalType.new(type, mutable, shared: shared, thread_local: !shared)
    end

    # Whether `(shared …)` follows rather than `(thread_local …)`, or `nil` if neither
    # does.
    private def global_share? : Bool?
      if @tokens.open?("shared")
        true
      elsif @tokens.open?("thread_local")
        false
      end
    end

    private def field_type : Types::FieldType
      Types::FieldType.new(*mutable { storage_type })
    end

    private def storage_type : Types::StorageType
      Types::PackedType.each { |type| return type if @tokens.keyword?(type.to_wat) }
      value_type
    end

    # Reads an address type. Returns whether it is `i64`.
    def address_type : Bool
      return true if @tokens.keyword?("i64")
      @tokens.keyword?("i32")
      false
    end

    def memory_type : Types::MemType
      memory_type(shared, address_type)
    end

    # Reads the word that marks something as shared, if it is there.
    def shared : Bool
      @tokens.keyword?("shared")
    end

    # Reads a memory type after its address type. It may have been marked as
    # *shared* before that or be marked at its end.
    def memory_type(shared : Bool, memory64 : Bool) : Types::MemType
      limits = limits(memory64)
      Types::MemType.new(limits, shared || shared())
    end

    def table_type : Types::TableType
      table_type(shared, address_type)
    end

    # Reads a table type after its address type.
    def table_type(shared : Bool, memory64 : Bool) : Types::TableType
      Types::TableType.new(limits(memory64), ref_type, shared)
    end

    # Reads limits after an address type.
    def limits(memory64 : Bool) : Types::Limits
      Types::Limits.new(@tokens.u64, @tokens.number? ? @tokens.u64 : nil, memory64)
    end

    # Reads every `(param …)` clause that follows. Raises for names unless they
    # are *allowed*.
    private def params(names_allowed : Bool) : Locals
      declarations("param", names_allowed)
    end

    # Reads every `(local …)` clause that follows.
    def locals : Locals
      declarations("local", true)
    end

    private def declarations(keyword : String, names_allowed : Bool) : Locals
      result = Locals.new
      while @tokens.open?(keyword)
        if names_allowed && (@tokens.peek.kind.id? || @tokens.annotation?("name"))
          result << {@tokens.binding, value_type}
        else
          until @tokens.closing?
            result << {TokenStream::Binding.new, value_type}
          end
        end
        @tokens.close
      end
      result
    end

    # Reads every `(result …)` clause that follows.
    def results : Array(Types::ValueType)
      result = [] of Types::ValueType
      while @tokens.open?("result")
        until @tokens.closing?
          result << value_type
        end
        @tokens.close
      end
      result
    end

    # Reads a reference to a function type, by index, by signature or both.
    # Returns the type's index and the function's parameters. Signatures that
    # are not defined yet are added to the module.
    def type_use(names_allowed = false) : {UInt32, Locals}
      explicit = explicit_type
      start = @tokens.peek
      params = params(names_allowed)
      signature = Types::FuncType.new(params.map(&.last), results)
      if explicit.nil?
        {@types.intern(signature), params}
      elsif start == @tokens.peek
        type = @types[explicit]?.try(&.func_type?)
        {explicit, type ? type.params.map { |param| {TokenStream::Binding.new, param} } : params}
      else
        @tokens.fail("unknown type #{explicit}", start) unless type = @types[explicit]?
        @tokens.fail("inline function type does not match type #{explicit}", start) unless type.func_type? == signature
        {explicit, params}
      end
    end

    private def explicit_type : UInt32?
      return unless @tokens.open?("type")
      @names.type.index.tap { @tokens.close }
    end

    def block_type : AST::BlockType
      start = @tokens.position
      return AST::BlockType.type_idx(type_use.first) if @tokens.opening?("type") || @tokens.opening?("param")
      results = results()
      case results.size
      when 0 then AST::BlockType.empty
      when 1 then AST::BlockType.value(results.first)
      else
        @tokens.position = start
        AST::BlockType.type_idx(type_use.first)
      end
    end

    # Reads the contents of a `(type …)` definition, which has *index*.
    def definition(index : UInt32) : Types::SubType
      @tokens.binding
      unless @tokens.open?("sub")
        type, shared = shared_type(index)
        return Types::SubType.new(type, shared: shared)
      end
      final = @tokens.keyword?("final")
      supertypes = [] of UInt32
      while supertype = @names.type.index?
        supertypes << supertype
      end
      type, shared = shared_type(index)
      @tokens.close
      Types::SubType.new(type, final, supertypes, shared)
    end

    # Reads a type that may be wrapped in `(shared …)`.
    private def shared_type(index : UInt32) : {Types::CompositeType, Bool}
      return {composite_type(index), false} unless @tokens.open?("shared")
      type = composite_type(index)
      @tokens.close
      {type, true}
    end

    private def composite_type(index : UInt32) : Types::CompositeType
      type = if @tokens.open?("func")
               params = params(names_allowed: true)
               check_names(params)
               Types::FuncType.new(params.map(&.last), results)
             elsif @tokens.open?("struct")
               Types::StructType.new(fields(@names.define_fields(index)))
             else
               @tokens.open("array")
               Types::ArrayType.new(field_type)
             end
      @tokens.close
      type
    end

    private def check_names(params : Locals) : Nil
      names = NameSpace.new(@tokens, "local")
      params.each { |binding, _| names.define(binding) }
    end

    private def fields(names : NameSpace) : Array(Types::FieldType)
      fields = [] of Types::FieldType
      while @tokens.open?("field")
        if @tokens.peek.kind.id? || @tokens.annotation?("name")
          names.define(@tokens.binding)
          fields << field_type
        else
          until @tokens.closing?
            names.define
            fields << field_type
          end
        end
        @tokens.close
      end
      fields
    end
  end
end
