require "./custom_placement"
require "./instruction_printer"

module Awsm::Text
  # Writes modules in the WebAssembly text format.
  #
  # Parsing the output gives an equivalent module: every reference is printed
  # as an index, and type definitions are all explicit.
  #
  # ```
  # mod = Awsm::Text::Parser.parse("(func (export \"f\") (result i32) (i32.const 1))")
  # puts Awsm::Text::Printer.print(mod)
  # # (module
  # #   (type (;0;) (func (result i32)))
  # #   (func (;0;) (type 0)
  # #     i32.const 1)
  # #   (export "f" (func 0)))
  # ```
  class Printer
    @instructions : InstructionPrinter

    # Returns the text of *mod*.
    def self.print(mod : AST::Module) : String
      String.build { |io| new(io).print(mod) }
    end

    # Writes to *io*, indenting each level by *indent*.
    def initialize(@io : IO, @indent : String = "  ")
      @instructions = InstructionPrinter.new(@io, @indent)
    end

    # Writes *bytes* to *io* as a string literal.
    def self.string(io : IO, bytes : Bytes) : Nil
      io << '"'
      bytes.each do |byte|
        case char = byte.unsafe_chr
        when '"', '\\' then io << '\\' << char
        when ' '..'~'  then io << char
        else                io << '\\' << byte.to_s(16, precision: 2)
        end
      end
      io << '"'
    end

    # Writes *mod* without a trailing newline.
    def print(mod : AST::Module) : Nil
      @io << "(module"
      types(mod.types)
      mod.imports.each { |import| import(import) }
      mod.functions.each_with_index(mod.import_func_count) { |function, index| function(function, index) }
      mod.tables.each_with_index(mod.import_table_count) do |table, index|
        field("table", index) do
          @io << ' ' << table.table_type
          table.init.try { |init| @instructions.inline(init) }
        end
      end
      mod.memories.each_with_index(mod.import_memory_count) do |memory, index|
        field("memory", index) { @io << ' ' << memory }
      end
      mod.tags.each_with_index(mod.import_tag_count) do |tag, index|
        field("tag", index) { @io << " (type " << tag.type_idx << ')' }
      end
      mod.globals.each_with_index(mod.import_global_count) do |global, index|
        field("global", index) do
          @io << ' ' << global.global_type
          @instructions.inline(global.init)
        end
      end
      mod.exports.each { |export| export(export) }
      mod.start.try { |start| field("start") { @io << ' ' << start } }
      mod.elements.each_with_index { |element, index| element(element, index) }
      mod.data.each_with_index { |data, index| data(data, index) }
      mod.custom_sections.each { |section| custom_section(section) }
      @io << ')'
    end

    private def line(depth : Int32) : Nil
      @io << '\n'
      depth.times { @io << @indent }
    end

    # Writes a definition. The block writes what follows its keyword.
    private def field(keyword : String, index : Int? = nil, depth = 1, &) : Nil
      line(depth)
      @io << '(' << keyword
      @io << " (;" << index << ";)" if index
      yield
      @io << ')'
    end

    private def types(section : Types::TypeSection) : Nil
      section.groups.each do |group|
        if group.size == 1
          type(section[group.begin], group.begin, 1)
        else
          field("rec") do
            group.each { |index| type(section[index], index, 2) }
          end
        end
      end
    end

    private def type(type : Types::SubType, index : Int32, depth : Int32) : Nil
      field("type", index, depth) do
        @io << ' '
        type_definition(type)
      end
    end

    # Writes what a `(type …)` definition of *type* contains.
    def type_definition(type : Types::SubType) : Nil
      return shared_type(type) if type.final? && type.super_types.empty?
      @io << "(sub"
      @io << " final" if type.final?
      type.super_types.each { |supertype| @io << ' ' << supertype }
      @io << ' '
      shared_type(type)
      @io << ')'
    end

    private def shared_type(type : Types::SubType) : Nil
      @io << "(shared " if type.shared?
      composite_type(type.composite)
      @io << ')' if type.shared?
    end

    private def composite_type(type : Types::CompositeType) : Nil
      case type
      in Types::FuncType
        @io << "(func"
        value_types("param", type.params)
        value_types("result", type.results)
      in Types::StructType
        @io << "(struct"
        type.fields.each do |field|
          @io << " (field "
          field_type(field)
          @io << ')'
        end
      in Types::ArrayType
        @io << "(array "
        field_type(type.element)
      end
      @io << ')'
    end

    private def value_types(keyword : String, types : Indexable(Types::ValueType)) : Nil
      return if types.empty?
      @io << " (" << keyword
      types.each { |type| @io << ' ' << type }
      @io << ')'
    end

    private def field_type(field : Types::FieldType) : Nil
      @io << "(mut " if field.mutable?
      case type = field.storage_type
      in Types::PackedType then @io << type.to_wat
      in Types::ValueType  then @io << type
      end
      @io << ')' if field.mutable?
    end

    private def import(import : AST::Import) : Nil
      field("import") do
        @io << ' '
        string(import.module_name.to_slice)
        @io << ' '
        string(import.name.to_slice)
        @io << " (" << import.kind.to_wat << ' '
        case descriptor = import.descriptor
        in AST::Import::FunctionImport then @io << "(type " << descriptor.type_idx << ')'
        in AST::Import::TableImport    then @io << descriptor.table_type
        in AST::Import::MemoryImport   then @io << descriptor.mem_type
        in AST::Import::GlobalImport   then @io << descriptor.global_type
        in AST::Import::TagImport      then @io << "(type " << descriptor.tag_type.type_idx << ')'
        end
        @io << ')'
      end
    end

    private def function(function : AST::Function, index : UInt32) : Nil
      field("func", index) do
        @io << " (type " << function.type_idx << ')'
        unless function.locals.empty?
          line(2)
          @io << "(local"
          function.locals.each { |type| @io << ' ' << type }
          @io << ')'
        end
        @instructions.lines(function.body, 2)
      end
    end

    private def export(export : AST::Export) : Nil
      field("export") do
        @io << ' '
        string(export.name.to_slice)
        @io << " (" << export.kind.to_wat << ' ' << export.index << ')'
      end
    end

    private def element(element : AST::Element, index : Int32) : Nil
      field("elem", index) do
        @io << " (table " << element.table_idx << ')' if element.mode.active?
        @io << " declare" if element.mode.declarative?
        offset(element.offset)
        if functions = function_references(element)
          @io << " func"
          functions.each { |function| @io << ' ' << function }
        else
          @io << (element.shared? ? " (shared " : " ") << element.elem_type
          @io << ')' if element.shared?
          element.init.each { |init| expression("item", init) }
        end
      end
    end

    # Indices of the functions *element* consists of, or `nil` if it has
    # another type or contains other expressions.
    private def function_references(element : AST::Element) : Array(UInt32)?
      return if element.shared?
      return unless element.elem_type == Types::ValueType.ref(Types::AbstractHeapType::Func, nullable: false)
      element.init.map do |init|
        reference = init.first?
        return unless init.size == 1 && reference.is_a?(AST::RefFuncInstruction)
        reference.func_idx
      end
    end

    private def data(data : AST::Data, index : Int32) : Nil
      field("data", index) do
        @io << " (memory " << data.mem_idx << ')' if data.mode.active?
        offset(data.offset)
        @io << (data.shared? ? " shared " : " ")
        string(data.init)
      end
    end

    private def offset(offset : AST::Expression?) : Nil
      expression("offset", offset) if offset
    end

    private def expression(keyword : String, body : AST::Expression) : Nil
      @io << " (" << keyword
      @instructions.inline(body)
      @io << ')'
    end

    private def custom_section(section : AST::CustomSection) : Nil
      line(1)
      @io << "(@custom "
      string(section.name.to_slice)
      @io << ' ' << CustomPlacement.to_wat(section.after) << ' '
      string(section.data)
      @io << ')'
    end

    private def string(bytes : Bytes) : Nil
      Printer.string(@io, bytes)
    end
  end
end
