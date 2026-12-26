require "./custom_placement"
require "./instruction_parser"
require "./name_section"

module Awsm::Text
  # Parses modules in the WebAssembly text format.
  #
  # Identifiers are resolved to indices. They are in the result only as the custom
  # section `name`, which debuggers read, and only if *names* asks for that. The section
  # always has names from `(@name …)`. Of other annotations, `(@custom …)` becomes a
  # custom section, `(@metadata.code.branch_hint …)` is checked, and the rest ignored.
  #
  # ```
  # mod = Awsm::Text::Parser.parse("(module (func (export \"f\")))")
  # mod.exports.first.name # => "f"
  # ```
  class Parser
    private alias Kind = Types::ExternalKind

    # A definition located by the first pass over a module. *position* is that
    # of the token after the keyword and *index* that of the definition, if it
    # has one.
    private record Field, keyword : Token, position : Int32, index : UInt32

    # The first function, table, memory, global or tag that is not an import.
    @first_definition : String?
    @module : AST::Module
    @module_name : String?
    # The names of the parameters and locals of functions, and of their labels.
    @local_names = {} of UInt32 => NameSpace
    @label_ids = {} of UInt32 => Hash(UInt32, String)
    @label_names = {} of UInt32 => Hash(UInt32, String)
    @functions : Types::ValueType = Types::ValueType.ref(Types::AbstractHeapType::Func, nullable: false)

    # Parses *source*, which holds one module. The `(module …)` around its
    # definitions is optional. Raises `ParserError` if it is malformed;
    # *filename* is for error messages. With *names*, what has no `(@name …)` is
    # called like its identifier in the section `name`.
    def self.parse(source : String, filename : String? = nil, *, names : Bool = false) : AST::Module
      tokens = TokenStream.new(source, filename, annotations: Lexer::CORE_ANNOTATIONS)
      wrapped = tokens.open?("module")
      id = tokens.id? if wrapped
      mod = new(tokens, filename, id, names).parse_fields
      tokens.close if wrapped
      tokens.unexpected unless tokens.peek.kind.end_of_file?
      mod
    end

    # Creates a parser for a module that is part of a larger text.
    def initialize(@tokens : TokenStream, filename : String? = nil)
      initialize(@tokens, filename, nil, false)
    end

    # With *identifiers*, these get into the section `name`, *id* as that of the module.
    protected def initialize(@tokens : TokenStream, filename : String?, @id : Token?, @identifiers : Bool)
      @module = AST::Module.new(filename)
      @names = ModuleNames.new(@tokens)
      @types = TypeParser.new(@tokens, @names, @module.types)
      @instructions = InstructionParser.new(@tokens, @names, @types)
    end

    # Reads the definitions of one module, up to a closing parenthesis or the
    # end of the source, neither of which is consumed. Can only be called once.
    def parse_fields : AST::Module
      # Definitions can refer to later ones, so names are collected first. The
      # same goes for types, as signatures may be repeated or added inline.
      fields = scan_fields
      finish = @tokens.position
      types, others = fields.partition { |field| field.keyword.text.in?("type", "rec") }
      types.each { |field| parse(field) { type_definition(field) } }
      others.each { |field| parse(field) { definition(field) } }
      @tokens.position = finish
      name_section
      @module
    end

    # Adds the custom section with names, unless there is nothing to put into it or the
    # source has its own.
    private def name_section : Nil
      return if @module.custom_sections.any? { |section| section.name == "name" }
      ids = @identifiers
      name = @module_name || (@id.try(&.text) if ids)
      section = NameSection.new
      section.name(0, name) if name
      section.names(1, @names.func.names(ids))
      section.nested(2, @local_names.transform_values(&.names(ids)))
      section.nested(3, ids ? @label_ids.merge(@label_names) { |_, known, given| known.merge(given) } : @label_names)
      {@names.type, @names.table, @names.memory, @names.global, @names.elem, @names.data}.each_with_index(4) do |names, number|
        section.names(number, names.names(ids))
      end
      section.nested(10, @names.fields.transform_values(&.names(ids)))
      section.names(11, @names.tag.names(ids))
      @module.custom_sections << AST::CustomSection.new("name", section.to_slice) unless section.empty?
    end

    private def parse(field : Field, &) : Nil
      @tokens.position = field.position
      yield
      @tokens.close
    end

    private def scan_fields : Array(Field)
      fields = [] of Field
      until @tokens.closing? || @tokens.peek.kind.end_of_file?
        if @tokens.annotation?("name")
          @tokens.fail("multiple names of a module", @tokens.peek) if @module_name && fields.empty?
          @tokens.fail("misplaced @name annotation", @tokens.peek) unless fields.empty?
          @module_name = @tokens.annotated_name
          next
        elsif @tokens.annotation?("custom")
          fields << Field.new(@tokens.next, @tokens.position, 0_u32)
        else
          @tokens.unexpected unless @tokens.peek.kind.left_paren?
          @tokens.next
          keyword = @tokens.keyword_token
          fields << Field.new(keyword, @tokens.position, declare(keyword))
        end
        skip_field(fields.last.keyword)
      end
      fields
    end

    # Adds the name of a definition to the module's names. Returns its index.
    private def declare(keyword : Token) : UInt32
      case keyword.text
      when "rec"
        first = @names.type.size
        while @tokens.open?("type")
          @names.type.define(@tokens.binding)
          skip_field(keyword)
        end
        first
      when "import"
        @tokens.name
        @tokens.name
        @tokens.unexpected unless @tokens.next.kind.left_paren?
        declare(@tokens.keyword_token).tap { skip_field(keyword) }
      when "type", "func", "table", "memory", "global", "tag", "elem", "data"
        names(keyword.text).define(@tokens.binding)
      when "export", "start"
        0_u32
      else
        @tokens.fail("unexpected token #{keyword}", keyword)
      end
    end

    private def names(kind : String) : NameSpace
      case kind
      when "type"   then @names.type
      when "func"   then @names.func
      when "table"  then @names.table
      when "memory" then @names.memory
      when "global" then @names.global
      when "tag"    then @names.tag
      when "elem"   then @names.elem
      else               @names.data
      end
    end

    # Advances past the end of a definition. Tables and memories may contain a
    # segment, which is counted along with the others.
    private def skip_field(keyword : Token) : Nil
      depth = 1
      while depth > 0
        if depth == 1
          @names.elem.define if keyword.text == "table" && @tokens.opening?("elem")
          @names.data.define if keyword.text == "memory" && @tokens.opening?("data")
        end
        case @tokens.next.kind
        when .left_paren?, .annotation? then depth += 1
        when .right_paren?              then depth -= 1
        when .end_of_file?              then @tokens.unexpected
        end
      end
    end

    private def type_definition(field : Field) : Nil
      return @module.types << @types.definition(field.index) if field.keyword.text == "type"
      group = [] of Types::SubType
      while @tokens.open?("type")
        group << @types.definition(field.index + group.size)
        @tokens.close
      end
      @module.types.add_group(group)
    end

    private def definition(field : Field) : Nil
      return custom_section if field.keyword.kind.annotation?
      case field.keyword.text
      when "import" then import(field)
      when "func"   then function(field)
      when "table"  then table(field)
      when "memory" then memory(field)
      when "global" then global(field)
      when "tag"    then tag(field)
      when "export" then export
      when "start"
        @tokens.fail("multiple start sections", field.keyword) if @module.start
        @module.start = @names.func.index
      when "elem" then element
      else             data
      end
    end

    private def import(field : Field) : Nil
      module_name, name = @tokens.name, @tokens.name
      @tokens.next
      descriptor = import_descriptor(@tokens.keyword)
      @tokens.close
      add_import(field, module_name, name, descriptor)
    end

    private def import_descriptor(keyword : String) : AST::Import::Descriptor
      @tokens.binding
      case keyword
      when "func"   then AST::Import::FunctionImport.new(signature)
      when "table"  then AST::Import::TableImport.new(@types.table_type)
      when "memory" then AST::Import::MemoryImport.new(@types.memory_type)
      when "global" then AST::Import::GlobalImport.new(@types.global_type)
      when "tag"    then AST::Import::TagImport.new(Types::TagType.new(signature))
      else               @tokens.unexpected(@tokens.peek(-1))
      end
    end

    private def add_import(field : Field, module_name : String, name : String, descriptor : AST::Import::Descriptor) : Nil
      @first_definition.try { |kind| @tokens.fail("import after #{kind}", field.keyword) }
      @module.imports << AST::Import.new(module_name, name, descriptor)
    end

    # Reads a type use that may name parameters, although nothing can refer to
    # them.
    private def signature : UInt32
      type, params = @types.type_use(names_allowed: true)
      local_names(params)
      type
    end

    # Reads the name and exports at the start of a definition, and the rest of
    # it if it is an import. Returns whether it is one.
    private def import_or_exports?(field : Field, kind : Types::ExternalKind) : Bool
      @tokens.binding
      while @tokens.open?("export")
        @module.exports << AST::Export.new(@tokens.name, kind, field.index)
        @tokens.close
      end
      if @tokens.open?("import")
        module_name, name = @tokens.name, @tokens.name
        @tokens.close
        add_import(field, module_name, name, import_descriptor(field.keyword.text))
        return true
      end
      @first_definition ||= field.keyword.text
      false
    end

    private def function(field : Field) : Nil
      return if import_or_exports?(field, Kind::Function)
      type, params = @types.type_use(names_allowed: true)
      names = local_names(params)
      locals = @types.locals
      locals.each do |binding, _|
        id = binding.id
        # Parameters of a type that is only added by a later signature are not
        # known yet, and neither are the indices of the locals after them.
        @tokens.fail("unknown type #{type}", id) if id && @module.types[type]?.nil?
        names.define(binding)
      end
      @local_names[field.index] = names
      @instructions.with_locals(names) do |labels|
        @module.functions << AST::Function.new(type, locals.map(&.last), @instructions.expression)
        @label_ids[field.index] = labels.ids.dup unless labels.ids.empty?
        @label_names[field.index] = labels.names.dup unless labels.names.empty?
      end
    end

    private def local_names(params : TypeParser::Locals) : NameSpace
      names = NameSpace.new(@tokens, "local")
      params.each { |binding, _| names.define(binding) }
      names
    end

    private def table(field : Field) : Nil
      return if import_or_exports?(field, Kind::Table)
      shared = @types.shared
      memory64 = @types.address_type
      # A shared table with 64-bit indices has no short form.
      if @tokens.number? || (shared && memory64)
        type = @types.table_type(shared, memory64)
        init = @instructions.expression unless @tokens.closing?
        @module.tables << AST::Table.new(type, init)
      else
        type = @types.ref_type
        @tokens.open("elem")
        functions = @tokens.index?
        init = functions ? function_references : element_expressions
        @tokens.close
        @module.tables << AST::Table.new(Types::TableType.new(Types::Limits.new(init.size, init.size, memory64), type, shared))
        # A list of functions has a more precise type than most tables.
        type = @functions if functions && type.func_ref?
        @module.elements << AST::Element.active(field.index, start_of(memory64), type, init, shared)
      end
    end

    private def memory(field : Field) : Nil
      return if import_or_exports?(field, Kind::Memory)
      shared = @types.shared
      memory64 = @types.address_type
      if @tokens.open?("data")
        bytes = @tokens.strings
        @tokens.close
        pages = (bytes.size.to_i64 + 0xffff) >> 16
        @module.memories << Types::MemType.new(Types::Limits.new(pages, pages, memory64), shared)
        @module.data << AST::Data.active(field.index, start_of(memory64), bytes)
      else
        @module.memories << @types.memory_type(shared, memory64)
      end
    end

    private def start_of(memory64 : Bool) : AST::Expression
      [memory64 ? AST::I64ConstInstruction.new(0_i64) : AST::I32ConstInstruction.new(0)] of AST::Instruction
    end

    private def global(field : Field) : Nil
      return if import_or_exports?(field, Kind::Global)
      @module.globals << AST::Global.new(@types.global_type, @instructions.expression)
    end

    private def tag(field : Field) : Nil
      return if import_or_exports?(field, Kind::Tag)
      @module.tags << Types::TagType.new(signature)
    end

    private def export : Nil
      name = @tokens.name
      @tokens.unexpected unless @tokens.next.kind.left_paren?
      token = @tokens.keyword_token
      kind = Kind.values.find { |kind| token.atom?(kind.to_wat) } || @tokens.unexpected(token)
      @module.exports << AST::Export.new(name, kind, names(token.text).index)
      @tokens.close
    end

    private def element : Nil
      @tokens.binding
      if @tokens.keyword?("declare")
        @module.elements << AST::Element.declarative(*element_list)
      elsif @tokens.peek.kind.left_paren? && !@tokens.opening?("ref") && !@tokens.opening?("shared")
        explicit = @tokens.opening?("table")
        table = use("table", @names.table)
        offset = wrapped_expression("offset")
        plain = !explicit && (@tokens.index? || @tokens.closing?)
        type, init, shared = plain ? {@functions, function_references, false} : element_list
        @module.elements << AST::Element.active(table, offset, type, init, shared)
      else
        @module.elements << AST::Element.passive(*element_list)
      end
    end

    # Reads the reference to a table or memory in a segment, or 0 without one.
    private def use(keyword : String, names : NameSpace) : UInt32
      return 0_u32 unless @tokens.open?(keyword)
      names.index.tap { @tokens.close }
    end

    # Reads an expression in `(…)`, or a single instruction without the
    # keyword.
    private def wrapped_expression(keyword : String) : AST::Expression
      return @instructions.folded_instruction unless @tokens.open?(keyword)
      @instructions.expression.tap { @tokens.close }
    end

    # Reads the type and contents of an element segment, and whether it is shared.
    private def element_list : {Types::ValueType, Array(AST::Expression), Bool}
      return {@functions, function_references, false} if @tokens.keyword?("func")
      # What is in a shared segment has a type in parentheses, unlike in the short
      # form of a shared type.
      shared = @tokens.opening?("shared") && @tokens.peek(2).kind.left_paren?
      @tokens.open("shared") if shared
      type = @types.ref_type
      @tokens.close if shared
      {type, element_expressions, shared}
    end

    private def element_expressions : Array(AST::Expression)
      expressions = [] of AST::Expression
      until @tokens.closing?
        expressions << wrapped_expression("item")
      end
      expressions
    end

    private def function_references : Array(AST::Expression)
      references = [] of AST::Expression
      while index = @names.func.index?
        references << [AST::RefFuncInstruction.new(index)] of AST::Instruction
      end
      references
    end

    private def data : Nil
      @tokens.binding
      @module.data << if @tokens.peek.kind.left_paren?
        memory, offset, shared = use("memory", @names.memory), wrapped_expression("offset"), @types.shared
        AST::Data.active(memory, offset, @tokens.strings, shared)
      else
        shared = @types.shared
        AST::Data.passive(@tokens.strings, shared)
      end
    end

    # Reads the contents of a `(@custom …)` annotation.
    private def custom_section : Nil
      name = @tokens.name
      after = AST::SectionKind::Data
      if @tokens.open?("before")
        after = CustomPlacement.before(section_name)
        @tokens.close
      elsif @tokens.open?("after")
        after = CustomPlacement.after(section_name)
        @tokens.close
      end
      @module.custom_sections << AST::CustomSection.new(name, @tokens.strings, after)
    end

    private def section_name : String
      token = @tokens.peek
      name = @tokens.keyword
      @tokens.fail("unknown section #{name}", token) unless CustomPlacement::NAMES.has_key?(name)
      name
    end
  end
end
