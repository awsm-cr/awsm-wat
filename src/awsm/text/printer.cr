require "awsm-ast"

# Tools for lexing, parsing, and printing WebAssembly Text (WAT) format.
#
# ```
# mod = Awsm::Text::Parser.parse("(module (func))")
# wat = Awsm::Text::Printer.print(mod)
# ```
module Awsm::Text
  # Printer for converting Abstract Syntax Tree (AST) back to WebAssembly Text (WAT) format.
  #
  # The `Printer` class takes an AST representation of a WebAssembly module and
  # generates human-readable WAT source code. It handles:
  #
  # - Pretty-printing with configurable indentation
  # - Module structure (types, imports, functions, tables, memories, globals, exports)
  # - All instruction types with proper formatting
  # - Numeric literals (integers and floats, including special values)
  # - String escaping for data sections
  # - Block structures with proper nesting
  #
  # ## Example
  #
  # ```
  # # Create a simple module
  # mod = Awsm::AST::Module.new
  #
  # # Print to string
  # wat = Awsm::Text::Printer.print(mod)
  # puts wat
  #
  # # Or print to IO with custom indentation
  # io = IO::Memory.new
  # printer = Awsm::Text::Printer.new(io, "    ") # 4-space indent
  # printer.print(mod)
  # ```
  #
  # ## Output Format
  #
  # The printer generates WAT in a standardized format:
  #
  # - 2-space indentation by default (configurable)
  # - Each module section on its own line
  # - Instructions indented within function bodies
  # - Block structures properly nested
  # - Numeric indices used instead of symbolic names
  #
  # ## Example Output
  #
  # ```wat
  # (module
  #   (type (func (param i32 i32) (result i32)))
  #   (func (type 0)
  #     local.get 0
  #     local.get 1
  #     i32.add))
  # ```
  class Printer
    @io : IO
    @indent : Int32
    @indent_str : String

    # Creates a new printer that writes formatted WAT output to `io`.
    #
    # - `io`: Target `IO` stream to write WAT output to.
    # - `indent_str`: Indentation string used for each nesting level (defaults to two spaces).
    #
    # ## Example
    #
    # ```
    # # Use default 2-space indentation
    # io = IO::Memory.new
    # printer = Awsm::Text::Printer.new(io)
    #
    # # Use 4-space indentation
    # printer = Awsm::Text::Printer.new(io, "    ")
    #
    # # Use tabs
    # printer = Awsm::Text::Printer.new(io, "\t")
    # ```
    def initialize(@io : IO, @indent_str : String = "  ")
      @indent = 0
    end

    # Prints a WebAssembly `AST::Module` in WAT format to the configured `IO`
    # and returns `nil`.
    #
    # Generates complete WAT source code for `mod`, including all types, imports,
    # functions, tables, memories, globals, exports, start function, element
    # segments, and data segments.
    #
    # - `mod`: The `AST::Module` to format as WAT.
    #
    # ## Example
    #
    # ```
    # mod = Awsm::AST::Module.new
    # io = IO::Memory.new
    # printer = Awsm::Text::Printer.new(io)
    # printer.print(mod)
    # puts io.to_s
    # ```
    def print(mod : AST::Module) : Nil
      @io << "(module"
      @indent += 1

      # Print types
      mod.types.each do |func_type|
        print_newline
        print_func_type_def(func_type)
      end

      # Print imports
      mod.imports.each do |import|
        print_newline
        print_import(import)
      end

      # Print functions
      mod.functions.each_with_index do |func, idx|
        print_newline
        print_function(func, mod.function_types[idx]?)
      end

      # Print tables
      mod.tables.each do |table|
        print_newline
        print_table(table)
      end

      # Print memories
      mod.memories.each do |memory|
        print_newline
        print_memory(memory)
      end

      # Print globals
      mod.globals.each do |global|
        print_newline
        print_global(global)
      end

      # Print exports
      mod.exports.each do |export|
        print_newline
        print_export(export)
      end

      # Print start
      if start = mod.start
        print_newline
        print_start(start)
      end

      # Print elements
      mod.elements.each do |element|
        print_newline
        print_element(element)
      end

      # Print data
      mod.data.each do |data|
        print_newline
        print_data(data)
      end

      @indent -= 1
      @io << ")"
    end

    # Print newline and indentation
    private def print_newline : Nil
      @io << "\n"
      @indent.times { @io << @indent_str }
    end

    # Print value type
    private def print_value_type(vt : Types::ValueType) : Nil
      case vt
      when .i32?
        @io << "i32"
      when .i64?
        @io << "i64"
      when .f32?
        @io << "f32"
      when .f64?
        @io << "f64"
      when .func_ref?
        @io << "funcref"
      when .extern_ref?
        @io << "externref"
      end
    end

    # Print function type definition
    private def print_func_type_def(func_type : Types::FuncType) : Nil
      @io << "(type (func"

      # Parameters
      unless func_type.params.types.empty?
        @io << " (param"
        func_type.params.types.each do |param|
          @io << " "
          print_value_type(param)
        end
        @io << ")"
      end

      # Results
      unless func_type.results.types.empty?
        @io << " (result"
        func_type.results.types.each do |result|
          @io << " "
          print_value_type(result)
        end
        @io << ")"
      end

      @io << "))"
    end

    # Print import
    private def print_import(import : AST::Import) : Nil
      @io << "(import \"" << import.module_name << "\" \"" << import.name << "\""

      case import.kind
      when .function?
        descriptor = import.descriptor.as(AST::Import::FunctionImport)
        @io << " (func (type " << descriptor.type_idx << "))"
      when .table?
        descriptor = import.descriptor.as(AST::Import::TableImport)
        @io << " (table "
        print_table_type(descriptor.table_type)
        @io << ")"
      when .memory?
        descriptor = import.descriptor.as(AST::Import::MemoryImport)
        @io << " (memory "
        print_limits(descriptor.mem_type.limits)
        @io << ")"
      when .global?
        descriptor = import.descriptor.as(AST::Import::GlobalImport)
        @io << " (global "
        print_global_type(descriptor.global_type)
        @io << ")"
      end

      @io << ")"
    end

    # Print function
    private def print_function(func : AST::Function, type_idx : UInt32?) : Nil
      @io << "(func"

      if type_idx
        @io << " (type " << type_idx << ")"
      end

      # Print locals
      unless func.locals.empty?
        @io << " (local"
        func.locals.each do |local|
          @io << " "
          print_value_type(local)
        end
        @io << ")"
      end

      # Print body
      @indent += 1
      func.body.each do |instr|
        print_newline
        print_instruction(instr)
      end
      @indent -= 1

      @io << ")"
    end

    # Print instruction
    private def print_instruction(instr : AST::Instruction) : Nil
      case instr
      when AST::SimpleInstruction
        @io << instr.opcode.to_name
      when AST::BlockInstruction
        print_block(instr)
      when AST::IfInstruction
        print_if(instr)
      when AST::BrInstruction
        @io << instr.opcode.to_name << " " << instr.label_idx
      when AST::BrTableInstruction
        @io << "br_table"
        instr.labels.each do |label|
          @io << " " << label
        end
        @io << " " << instr.default_label
      when AST::CallInstruction
        @io << "call " << instr.func_idx
      when AST::CallIndirectInstruction
        @io << "call_indirect (type " << instr.type_idx << ")"
      when AST::SelectTypedInstruction
        @io << "select (result"
        instr.types.each do |type|
          @io << " "
          print_value_type(type)
        end
        @io << ")"
      when AST::VarInstruction
        @io << instr.opcode.to_name << " " << instr.index
      when AST::TableInstruction
        @io << instr.opcode.to_name << " " << instr.table_idx
      when AST::MemoryInstruction
        @io << instr.opcode.to_name
        if instr.memarg.offset != 0
          @io << " offset=" << instr.memarg.offset
        end
        if instr.memarg.align != natural_alignment(instr.opcode)
          @io << " align=" << (1_u32 << instr.memarg.align)
        end
      when AST::MemorySizeGrowInstruction
        @io << instr.opcode.to_name
      when AST::I32ConstInstruction
        @io << "i32.const " << instr.value
      when AST::I64ConstInstruction
        @io << "i64.const " << instr.value
      when AST::F32ConstInstruction
        @io << "f32.const "
        print_float32(instr.value)
      when AST::F64ConstInstruction
        @io << "f64.const "
        print_float64(instr.value)
      when AST::RefNullInstruction
        @io << "ref.null "
        print_value_type(instr.ref_type)
      when AST::RefFuncInstruction
        @io << "ref.func " << instr.func_idx
      when AST::FcInstruction
        @io << instr.fc_opcode.to_name
      when AST::MemoryInitInstruction
        @io << "memory.init " << instr.data_idx
        if instr.mem_idx != 0
          @io << " " << instr.mem_idx
        end
      when AST::DataDropInstruction
        @io << "data.drop " << instr.data_idx
      when AST::MemoryCopyInstruction
        @io << "memory.copy"
        if instr.dest_mem != 0 || instr.src_mem != 0
          @io << " " << instr.dest_mem << " " << instr.src_mem
        end
      when AST::MemoryFillInstruction
        @io << "memory.fill"
        if instr.mem_idx != 0
          @io << " " << instr.mem_idx
        end
      when AST::TableInitInstruction
        @io << "table.init " << instr.elem_idx
        if instr.table_idx != 0
          @io << " " << instr.table_idx
        end
      when AST::ElemDropInstruction
        @io << "elem.drop " << instr.elem_idx
      when AST::TableCopyInstruction
        @io << "table.copy"
        if instr.dest_table != 0 || instr.src_table != 0
          @io << " " << instr.dest_table << " " << instr.src_table
        end
      when AST::TableGrowInstruction
        @io << "table.grow"
        if instr.table_idx != 0
          @io << " " << instr.table_idx
        end
      when AST::TableSizeInstruction
        @io << "table.size"
        if instr.table_idx != 0
          @io << " " << instr.table_idx
        end
      when AST::TableFillInstruction
        @io << "table.fill"
        if instr.table_idx != 0
          @io << " " << instr.table_idx
        end
      when AST::SimdInstruction
        @io << instr.simd_opcode.to_name
      when AST::SimdConstInstruction
        @io << "v128.const i8x16"
        instr.bytes.each do |b|
          @io << " 0x" << b.to_s(16).rjust(2, '0')
        end
      when AST::SimdShuffleInstruction
        @io << "i8x16.shuffle"
        instr.lanes.each do |l|
          @io << " " << l
        end
      when AST::SimdLaneInstruction
        @io << instr.simd_opcode.to_name << " " << instr.lane
      when AST::SimdMemInstruction
        @io << instr.simd_opcode.to_name
        @io << " " << instr.memarg.mem_idx if instr.memarg.mem_idx != 0
        @io << " offset=" << instr.memarg.offset if instr.memarg.offset != 0
        @io << " align=" << (1_u32 << instr.memarg.align) if instr.memarg.align != 0
      when AST::SimdMemLaneInstruction
        @io << instr.simd_opcode.to_name
        @io << " " << instr.memarg.mem_idx if instr.memarg.mem_idx != 0
        @io << " offset=" << instr.memarg.offset if instr.memarg.offset != 0
        @io << " align=" << (1_u32 << instr.memarg.align) if instr.memarg.align != 0
        @io << " " << instr.lane
      when AST::ReturnCallInstruction
        @io << "return_call " << instr.func_idx
      when AST::ReturnCallIndirectInstruction
        @io << "return_call_indirect"
        @io << " " << instr.table_idx if instr.table_idx != 0
        @io << " (type " << instr.type_idx << ")"
      when AST::CallRefInstruction
        @io << "call_ref " << instr.type_idx
      when AST::ReturnCallRefInstruction
        @io << "return_call_ref " << instr.type_idx
      when AST::BrOnNullInstruction
        @io << instr.opcode.to_name << " " << instr.label_idx
      when AST::ThrowInstruction
        @io << "throw " << instr.tag_idx
      when AST::TryTableInstruction
        @io << "try_table"
        instr.catches.each do |c|
          @io << " ("
          case c.kind
          when .catch?         then @io << "catch " << c.tag_idx << " " << c.label_idx
          when .catch_ref?     then @io << "catch_ref " << c.tag_idx << " " << c.label_idx
          when .catch_all?     then @io << "catch_all " << c.label_idx
          when .catch_all_ref? then @io << "catch_all_ref " << c.label_idx
          end
          @io << ")"
        end
        @indent += 1
        instr.body.each do |b|
          print_newline
          print_instruction(b)
        end
        @indent -= 1
        print_newline
        @io << "end"
      when AST::GcSimpleInstruction
        @io << instr.gc_opcode.to_name
      when AST::GcTypeInstruction
        @io << instr.gc_opcode.to_name << " " << instr.type_idx
      when AST::GcStructFieldInstruction
        @io << instr.gc_opcode.to_name << " " << instr.type_idx << " " << instr.field_idx
      when AST::GcArrayNewFixedInstruction
        @io << "array.new_fixed " << instr.type_idx << " " << instr.count
      when AST::GcArraySegInstruction
        @io << instr.gc_opcode.to_name << " " << instr.type_idx << " " << instr.seg_idx
      when AST::GcArrayCopyInstruction
        @io << "array.copy " << instr.dst_type_idx << " " << instr.src_type_idx
      when AST::GcRefCastInstruction
        @io << (instr.gc_opcode.ref_test? || instr.gc_opcode.ref_test_null? ? "ref.test " : "ref.cast ")
        @io << "(ref " << (instr.nullable? ? "null " : "") << instr.heap_type << ")"
      when AST::GcBrOnCastInstruction
        @io << instr.gc_opcode.to_name << " " << instr.label_idx
        @io << " (ref " << (instr.source_nullable? ? "null " : "") << instr.source_type << ")"
        @io << " (ref " << (instr.target_nullable? ? "null " : "") << instr.target_type << ")"
      end
    end

    # Print block instruction
    private def print_block(block : AST::BlockInstruction) : Nil
      @io << block.opcode.to_name

      # Block type
      case block.block_type.kind
      when .value_type?
        if vt = block.block_type.value_type
          @io << " (result "
          print_value_type(vt)
          @io << ")"
        end
      when .type_index?
        if idx = block.block_type.type_index
          @io << " (type " << idx << ")"
        end
      end

      # Body
      @indent += 1
      block.body.each do |instr|
        print_newline
        print_instruction(instr)
      end
      @indent -= 1
      print_newline
      @io << "end"
    end

    # Print if instruction
    private def print_if(if_instr : AST::IfInstruction) : Nil
      @io << "if"

      # Block type
      case if_instr.block_type.kind
      when .value_type?
        if vt = if_instr.block_type.value_type
          @io << " (result "
          print_value_type(vt)
          @io << ")"
        end
      when .type_index?
        if idx = if_instr.block_type.type_index
          @io << " (type " << idx << ")"
        end
      end

      # Then body
      @indent += 1
      if_instr.then_body.each do |instr|
        print_newline
        print_instruction(instr)
      end
      @indent -= 1

      # Else body
      unless if_instr.else_body.empty?
        print_newline
        @io << "else"
        @indent += 1
        if_instr.else_body.each do |instr|
          print_newline
          print_instruction(instr)
        end
        @indent -= 1
      end

      print_newline
      @io << "end"
    end

    # Print table
    private def print_table(table : Types::TableType) : Nil
      @io << "(table "
      print_table_type(table)
      @io << ")"
    end

    # Print table type
    private def print_table_type(table : Types::TableType) : Nil
      print_limits(table.limits)
      @io << " "
      print_value_type(table.elem_type)
    end

    # Print memory
    private def print_memory(mem : Types::MemType) : Nil
      @io << "(memory "
      print_limits(mem.limits)
      @io << ")"
    end

    # Print limits
    private def print_limits(limits : Types::Limits) : Nil
      @io << limits.min
      if max = limits.max
        @io << " " << max
      end
    end

    # Print global
    private def print_global(global : AST::Global) : Nil
      @io << "(global "
      print_global_type(global.global_type)
      @io << " "

      # Print init expression inline
      @io << "("
      global.init.each_with_index do |instr, idx|
        @io << " " if idx > 0
        print_instruction(instr)
      end
      @io << "))"
    end

    # Print global type
    private def print_global_type(gt : Types::GlobalType) : Nil
      if gt.mutable
        @io << "(mut "
        print_value_type(gt.value_type)
        @io << ")"
      else
        print_value_type(gt.value_type)
      end
    end

    # Print export
    private def print_export(export : AST::Export) : Nil
      @io << "(export \"" << export.name << "\" ("

      case export.kind
      when .function?
        @io << "func"
      when .table?
        @io << "table"
      when .memory?
        @io << "memory"
      when .global?
        @io << "global"
      end

      @io << " " << export.index << "))"
    end

    # Print start
    private def print_start(start : UInt32) : Nil
      @io << "(start " << start << ")"
    end

    # Print element
    private def print_element(elem : AST::Element) : Nil
      @io << "(elem"

      case elem.mode
      when .active?
        if elem.table_idx != 0
          @io << " (table " << elem.table_idx << ")"
        end
        @io << " ("
        if offset = elem.offset
          offset.each_with_index do |instr, idx|
            @io << " " if idx > 0
            print_instruction(instr)
          end
        end
        @io << ")"
      when .passive?
        @io << " declare"
      when .declarative?
        @io << " declare"
      end

      @io << " func"
      elem.init.each do |init_expr|
        @io << " "
        # For function references, just print the index
        init_expr.each do |instr|
          if instr.is_a?(AST::RefFuncInstruction)
            @io << instr.func_idx
          end
        end
      end

      @io << ")"
    end

    # Print data
    private def print_data(data : AST::Data) : Nil
      @io << "(data"

      case data.mode
      when .active?
        @io << " ("
        if offset = data.offset
          offset.each_with_index do |instr, idx|
            @io << " " if idx > 0
            print_instruction(instr)
          end
        end
        @io << ")"
      when .passive?
        # No mode indicator for passive
      end

      @io << " \""
      print_data_string(data.init)
      @io << "\")"
    end

    # Print data as escaped string
    private def print_data_string(data : Bytes) : Nil
      data.each do |byte|
        case byte.chr
        when '\t'
          @io << "\\t"
        when '\n'
          @io << "\\n"
        when '\r'
          @io << "\\r"
        when '"'
          @io << "\\\""
        when '\\'
          @io << "\\\\"
        else
          if byte >= 32 && byte < 127
            @io << byte.chr
          else
            @io << "\\" << byte.to_s(16).rjust(2, '0')
          end
        end
      end
    end

    # Print float32
    private def print_float32(value : Float32) : Nil
      if value.nan?
        @io << "nan"
      elsif value.infinite?
        @io << (value > 0 ? "inf" : "-inf")
      else
        @io << value
      end
    end

    # Print float64
    private def print_float64(value : Float64) : Nil
      if value.nan?
        @io << "nan"
      elsif value.infinite?
        @io << (value > 0 ? "inf" : "-inf")
      else
        @io << value
      end
    end

    # Get natural alignment for memory instruction
    private def natural_alignment(opcode : AST::Opcode) : UInt32
      case opcode
      when .i32_load?, .f32_load?, .i32_store?, .f32_store?
        2_u32 # 2^2 = 4 bytes
      when .i64_load?, .f64_load?, .i64_store?, .f64_store?
        3_u32 # 2^3 = 8 bytes
      when .i32_load16_s?, .i32_load16_u?, .i32_store16?,
           .i64_load16_s?, .i64_load16_u?, .i64_store16?
        1_u32 # 2^1 = 2 bytes
      when .i32_load8_s?, .i32_load8_u?, .i32_store8?,
           .i64_load8_s?, .i64_load8_u?, .i64_store8?
        0_u32 # 2^0 = 1 byte
      when .i64_load32_s?, .i64_load32_u?, .i64_store32?
        2_u32 # 2^2 = 4 bytes
      else
        0_u32
      end
    end

    # Convenience method that prints `mod` to a WAT `String` and returns it.
    #
    # Shorthand for creating an `IO::Memory` and a `Printer`, printing `mod`,
    # and returning the resulting string.
    #
    # - `mod`: The `AST::Module` to format as WAT.
    #
    # ## Example
    #
    # ```
    # mod = Awsm::AST::Module.new
    # wat = Awsm::Text::Printer.print(mod)
    # puts wat # => "(module)"
    # ```
    def self.print(mod : AST::Module) : String
      io = IO::Memory.new
      printer = new(io)
      printer.print(mod)
      io.to_s
    end
  end
end
