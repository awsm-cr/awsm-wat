require "logit"
require "awsm-ast"

require "./lexer"

# Tools for lexing, parsing, and printing WebAssembly Text (WAT) format.
#
# ```
# mod = Awsm::Text::Parser.parse("(module (func))")
# ```
module Awsm::Text
  # Parser for converting WebAssembly Text (WAT) format to Abstract Syntax Tree (AST).
  #
  # The `Parser` class takes a stream of tokens from the `Lexer` and builds an AST
  # representation of a WebAssembly module. It handles:
  #
  # - Module structure (types, imports, functions, tables, memories, globals, exports)
  # - Function definitions with parameters, results, locals, and body
  # - Instructions (all WebAssembly opcodes)
  # - Name resolution (converting symbolic names to indices)
  # - Block structures (block, loop, if/else)
  # - Memory and table operations
  #
  # ## Example
  #
  # ```
  # source = <<-WAT
  #   (module
  #     (func $add (param $a i32) (param $b i32) (result i32)
  #       local.get $a
  #       local.get $b
  #       i32.add))
  #   WAT
  #
  # # Parse from string
  # mod = Awsm::Text::Parser.parse(source)
  #
  # # Or use lexer + parser
  # lexer = Awsm::Text::Lexer.new(source)
  # parser = Awsm::Text::Parser.new(lexer)
  # mod = parser.parse
  # ```
  #
  # ## Name Resolution
  #
  # The parser automatically resolves symbolic names (identifiers starting with `$`)
  # to numeric indices. For example:
  #
  # - `$add` (function name) -> function index
  # - `$x` (local name) -> local index
  # - `$loop` (label name) -> label depth
  #
  # ## Instruction Parsing
  #
  # Instructions can be in either folded (nested) or flat format:
  #
  # ```wat
  # ;; Folded format
  # (i32.add (local.get $a) (local.get $b))
  #
  # ;; Flat format
  # local.get $a
  # local.get $b
  # i32.add
  # ```
  #
  # Both formats are supported and parsed into the same AST structure.
  class Parser
    @lexer : Lexer
    @current_token : Token
    @filename : String?

    # Name resolution tables
    @type_names : Hash(String, UInt32)
    @func_names : Hash(String, UInt32)
    @table_names : Hash(String, UInt32)
    @memory_names : Hash(String, UInt32)
    @global_names : Hash(String, UInt32)
    @local_names : Hash(String, UInt32)
    @label_names : Array(Hash(String, UInt32))

    # Creates a new parser backed by the given `lexer`.
    #
    # The parser maintains name resolution tables for converting symbolic names
    # to numeric indices during parsing.
    #
    # - `lexer`: The `Lexer` supplying tokens from WAT source text.
    # - `filename`: Optional source filename attached to the parsed `AST::Module`.
    #
    # ```
    # lexer = Awsm::Text::Lexer.new("(module)")
    # parser = Awsm::Text::Parser.new(lexer, "example.wat")
    # ```
    def initialize(@lexer : Lexer, @filename : String? = nil)
      @current_token = @lexer.next_token
      @type_names = {} of String => UInt32
      @func_names = {} of String => UInt32
      @table_names = {} of String => UInt32
      @memory_names = {} of String => UInt32
      @global_names = {} of String => UInt32
      @local_names = {} of String => UInt32
      @label_names = [] of Hash(String, UInt32)
    end

    # Parses the WAT token stream into a WebAssembly `AST::Module`.
    #
    # This is the main entry point for parsing. It expects a complete module
    # definition in the form `(module ...)` and returns the resulting `AST::Module`.
    #
    # Raises an exception if the source is not a valid WAT module.
    #
    # ## Example
    #
    # ```
    # lexer = Awsm::Text::Lexer.new("(module (func $f))")
    # parser = Awsm::Text::Parser.new(lexer)
    # mod = parser.parse
    # ```
    @[Logit::Log]
    def parse : AST::Module
      expect_lparen
      expect_keyword("module")

      module_ast = AST::Module.new(@filename)

      # Parse module items until we hit the closing paren
      until current_is_rparen?
        break if current_is_eof?

        expect_lparen
        keyword = expect_keyword

        case keyword
        when "type"
          parse_type_def(module_ast)
        when "import"
          parse_import(module_ast)
        when "func"
          parse_func(module_ast)
        when "table"
          parse_table(module_ast)
        when "memory"
          parse_memory(module_ast)
        when "global"
          parse_global(module_ast)
        when "export"
          parse_export(module_ast)
        when "start"
          parse_start(module_ast)
        when "elem"
          parse_elem(module_ast)
        when "data"
          parse_data(module_ast)
        else
          raise "Unknown module item: #{keyword} at #{@current_token.location}"
        end

        expect_rparen
      end

      expect_rparen # closing module paren

      module_ast
    end

    # Parse type definition
    private def parse_type_def(mod : AST::Module) : Nil
      # (type $name? (func ...))
      name = nil
      if current_is_identifier?
        name = consume_identifier
        @type_names[name] = mod.types.size.to_u32
      end

      expect_lparen
      expect_keyword("func")

      func_type = parse_func_type
      mod.types << func_type

      expect_rparen # func
    end

    # Parse function type
    private def parse_func_type : Types::FuncType
      params = [] of Types::ValueType
      results = [] of Types::ValueType

      while !current_is_rparen?
        expect_lparen
        keyword = expect_keyword

        case keyword
        when "param"
          # Can have multiple params in one (param ...)
          while !current_is_rparen?
            # Skip param name if present
            consume_identifier if current_is_identifier?
            params << parse_value_type
          end
        when "result"
          while !current_is_rparen?
            results << parse_value_type
          end
        else
          raise "Unexpected keyword in func type: #{keyword}"
        end

        expect_rparen
      end

      Types::FuncType.new(
        Types::ResultType.new(params),
        Types::ResultType.new(results)
      )
    end

    # Parse import
    private def parse_import(mod : AST::Module) : Nil
      # (import "module" "name" (func|table|memory|global ...))
      module_name = expect_string
      import_name = expect_string

      expect_lparen
      kind_keyword = expect_keyword

      case kind_keyword
      when "func"
        # (func $name? (type n)? (param ...)* (result ...)*)
        name = nil
        if current_is_identifier?
          name = consume_identifier
          @func_names[name] = mod.imports.size.to_u32
        end

        type_idx = if current_is_lparen?
                     peek = @lexer.peek_token
                     if peek.type.keyword? && peek.value == "type"
                       expect_lparen
                       expect_keyword("type")
                       idx = parse_u32
                       expect_rparen
                       idx
                     else
                       # Inline type definition - need to find or create type
                       func_type = parse_func_type
                       find_or_add_type(mod, func_type)
                     end
                   else
                     0_u32
                   end

        descriptor = AST::Import::FunctionImport.new(type_idx)
        import = AST::Import.new(module_name, import_name, AST::Import::ImportKind::Function, descriptor)
        mod.imports << import
      when "table"
        table_type = parse_table_type
        descriptor = AST::Import::TableImport.new(table_type)
        import = AST::Import.new(module_name, import_name, AST::Import::ImportKind::Table, descriptor)
        mod.imports << import
      when "memory"
        mem_type = parse_mem_type
        descriptor = AST::Import::MemoryImport.new(mem_type)
        import = AST::Import.new(module_name, import_name, AST::Import::ImportKind::Memory, descriptor)
        mod.imports << import
      when "global"
        global_type = parse_global_type
        descriptor = AST::Import::GlobalImport.new(global_type)
        import = AST::Import.new(module_name, import_name, AST::Import::ImportKind::Global, descriptor)
        mod.imports << import
      else
        raise "Unknown import kind: #{kind_keyword}"
      end

      expect_rparen # kind
    end

    # Parse function
    private def parse_func(mod : AST::Module) : Nil
      # (func $name? (export "name")? (type n)? (param ...)* (result ...)* (local ...)* body...)
      @local_names.clear

      name = nil
      if current_is_identifier?
        name = consume_identifier
        @func_names[name] = mod.functions.size.to_u32
      end

      # Handle inline export
      exports = [] of String
      while current_is_lparen?
        peek = @lexer.peek_token
        break unless peek.type.keyword? && peek.value == "export"
        expect_lparen
        expect_keyword("export")
        exports << expect_string
        expect_rparen
      end

      # Parse type
      type_idx = nil
      params = [] of Types::ValueType
      results = [] of Types::ValueType
      locals = [] of Types::ValueType

      if current_is_lparen?
        peek = @lexer.peek_token
        if peek.type.keyword? && peek.value == "type"
          expect_lparen
          expect_keyword("type")
          type_idx = parse_u32
          expect_rparen
        end
      end

      # Parse params, results, locals
      param_count = 0_u32
      while current_is_lparen?
        peek = @lexer.peek_token
        break unless peek.type.keyword? && (peek.value == "param" || peek.value == "result" || peek.value == "local")

        expect_lparen
        keyword = expect_keyword

        case keyword
        when "param"
          while !current_is_rparen?
            if current_is_identifier?
              param_name = consume_identifier
              @local_names[param_name] = param_count
              param_count += 1
            end
            params << parse_value_type
          end
        when "result"
          while !current_is_rparen?
            results << parse_value_type
          end
        when "local"
          while !current_is_rparen?
            if current_is_identifier?
              local_name = consume_identifier
              @local_names[local_name] = param_count + locals.size.to_u32
            end
            locals << parse_value_type
          end
        end

        expect_rparen
      end

      # If no explicit type, create one from params/results
      if type_idx.nil?
        func_type = Types::FuncType.new(Types::ResultType.new(params), Types::ResultType.new(results))
        type_idx = find_or_add_type(mod, func_type)
      end

      # Parse body
      body = [] of AST::Instruction
      until current_is_rparen?
        body << parse_instruction
      end

      func = AST::Function.new(type_idx, locals, body)
      mod.functions << func
      mod.function_types << type_idx

      # Add exports
      exports.each do |export_name|
        export = AST::Export.new(export_name, Types::ExternalKind::Function, mod.functions.size.to_u32 - 1)
        mod.exports << export
      end
    end

    # Parse table
    private def parse_table(mod : AST::Module) : Nil
      # (table $name? limits reftype)
      if current_is_identifier?
        name = consume_identifier
        @table_names[name] = mod.tables.size.to_u32
      end

      table_type = parse_table_type
      mod.tables << table_type
    end

    # Parse memory
    private def parse_memory(mod : AST::Module) : Nil
      # (memory $name? limits)
      if current_is_identifier?
        name = consume_identifier
        @memory_names[name] = mod.memories.size.to_u32
      end

      mem_type = parse_mem_type
      mod.memories << mem_type
    end

    # Parse global
    private def parse_global(mod : AST::Module) : Nil
      # (global $name? globaltype init_expr)
      if current_is_identifier?
        name = consume_identifier
        @global_names[name] = mod.globals.size.to_u32
      end

      global_type = parse_global_type

      # Parse init expression
      init = [] of AST::Instruction
      until current_is_rparen?
        init << parse_instruction
      end

      global = AST::Global.new(global_type, init)
      mod.globals << global
    end

    # Parse export
    private def parse_export(mod : AST::Module) : Nil
      # (export "name" (func|table|memory|global index))
      name = expect_string

      expect_lparen
      kind_keyword = expect_keyword

      kind = case kind_keyword
             when "func"   then Types::ExternalKind::Function
             when "table"  then Types::ExternalKind::Table
             when "memory" then Types::ExternalKind::Memory
             when "global" then Types::ExternalKind::Global
             else               raise "Unknown export kind: #{kind_keyword}"
             end

      index = parse_index(kind)
      expect_rparen

      export = AST::Export.new(name, kind, index)
      mod.exports << export
    end

    # Parse start
    private def parse_start(mod : AST::Module) : Nil
      # (start funcidx)
      func_idx = parse_func_index
      mod.start = func_idx
    end

    # Parse elem segment
    private def parse_elem(mod : AST::Module) : Nil
      # (elem (table n)? (offset init_expr) func funcidx*)
      # Simplified version for now
      table_idx = 0_u32

      # Check for (table n)
      if current_is_lparen?
        peek = @lexer.peek_token
        if peek.type.keyword? && peek.value == "table"
          expect_lparen
          expect_keyword("table")
          table_idx = parse_u32
          expect_rparen
        end
      end

      # Parse offset - inline expression in parentheses
      offset = nil
      if current_is_lparen?
        offset = [] of AST::Instruction
        expect_lparen
        until current_is_rparen?
          offset << parse_instruction
        end
        expect_rparen
      end

      # Expect 'func' keyword that indicates element type
      if current_is_keyword? && @current_token.value == "func"
        consume_keyword
      end

      # Parse function indices
      init = [] of Array(AST::Instruction)
      until current_is_rparen?
        func_idx = parse_func_index
        init << [AST::RefFuncInstruction.new(func_idx)] of AST::Instruction
      end

      elem = AST::Element.new(
        AST::Element::Mode::Active,
        table_idx,
        offset,
        Types::ValueType::FuncRef, # Element type for function references
        init
      )
      mod.elements << elem
    end

    # Parse data segment
    private def parse_data(mod : AST::Module) : Nil
      # (data (offset init_expr) "string")
      offset = nil

      if current_is_lparen?
        peek = @lexer.peek_token
        if peek.type.keyword? && peek.value == "offset"
          expect_lparen
          expect_keyword("offset")
          offset = [] of AST::Instruction
          until current_is_rparen?
            offset << parse_instruction
          end
          expect_rparen
        else
          # Inline offset
          offset = [] of AST::Instruction
          until current_is_rparen?
            offset << parse_instruction
            break if current_is_string?
          end
        end
      end

      # Parse data string
      data_string = expect_string
      data_bytes = data_string.to_slice

      data = AST::Data.new(
        AST::Data::Mode::Active,
        0_u32, # Default memory index
        offset,
        data_bytes
      )
      mod.data << data
    end

    # Parse instruction
    private def parse_instruction : AST::Instruction
      if current_is_lparen?
        # Folded/nested instruction
        expect_lparen
        instr = parse_instruction
        expect_rparen
        instr
      elsif current_is_keyword?
        keyword = consume_keyword

        # Try to parse as opcode
        if opcode = AST::Opcode.from_name(keyword)
          parse_instruction_for_opcode(opcode)
        elsif fc_opcode = AST::FcOpcode.from_name(keyword)
          parse_instruction_for_fc_opcode(fc_opcode)
        elsif simd_opcode = AST::SimdOpcode.from_name(keyword)
          parse_instruction_for_simd_opcode(simd_opcode)
        else
          raise "Unknown instruction: #{keyword} at #{@current_token.location}"
        end
      else
        raise "Expected instruction, got #{@current_token.type} at #{@current_token.location}"
      end
    end

    # Parse instruction based on opcode
    private def parse_instruction_for_opcode(opcode : AST::Opcode) : AST::Instruction
      case opcode
      when .unreachable?, .nop?, .return?, .drop?, .select?,
           .i32_eqz?, .i32_eq?, .i32_ne?, .i32_lt_s?, .i32_lt_u?, .i32_gt_s?, .i32_gt_u?, .i32_le_s?, .i32_le_u?, .i32_ge_s?, .i32_ge_u?,
           .i64_eqz?, .i64_eq?, .i64_ne?, .i64_lt_s?, .i64_lt_u?, .i64_gt_s?, .i64_gt_u?, .i64_le_s?, .i64_le_u?, .i64_ge_s?, .i64_ge_u?,
           .f32_eq?, .f32_ne?, .f32_lt?, .f32_gt?, .f32_le?, .f32_ge?,
           .f64_eq?, .f64_ne?, .f64_lt?, .f64_gt?, .f64_le?, .f64_ge?,
           .i32_clz?, .i32_ctz?, .i32_popcnt?, .i32_add?, .i32_sub?, .i32_mul?, .i32_div_s?, .i32_div_u?, .i32_rem_s?, .i32_rem_u?,
           .i32_and?, .i32_or?, .i32_xor?, .i32_shl?, .i32_shr_s?, .i32_shr_u?, .i32_rotl?, .i32_rotr?,
           .i64_clz?, .i64_ctz?, .i64_popcnt?, .i64_add?, .i64_sub?, .i64_mul?, .i64_div_s?, .i64_div_u?, .i64_rem_s?, .i64_rem_u?,
           .i64_and?, .i64_or?, .i64_xor?, .i64_shl?, .i64_shr_s?, .i64_shr_u?, .i64_rotl?, .i64_rotr?,
           .f32_abs?, .f32_neg?, .f32_ceil?, .f32_floor?, .f32_trunc?, .f32_nearest?, .f32_sqrt?,
           .f32_add?, .f32_sub?, .f32_mul?, .f32_div?, .f32_min?, .f32_max?, .f32_copysign?,
           .f64_abs?, .f64_neg?, .f64_ceil?, .f64_floor?, .f64_trunc?, .f64_nearest?, .f64_sqrt?,
           .f64_add?, .f64_sub?, .f64_mul?, .f64_div?, .f64_min?, .f64_max?, .f64_copysign?,
           .i32_wrap_i64?, .i32_trunc_f32_s?, .i32_trunc_f32_u?, .i32_trunc_f64_s?, .i32_trunc_f64_u?,
           .i64_extend_i32_s?, .i64_extend_i32_u?, .i64_trunc_f32_s?, .i64_trunc_f32_u?, .i64_trunc_f64_s?, .i64_trunc_f64_u?,
           .f32_convert_i32_s?, .f32_convert_i32_u?, .f32_convert_i64_s?, .f32_convert_i64_u?, .f32_demote_f64?,
           .f64_convert_i32_s?, .f64_convert_i32_u?, .f64_convert_i64_s?, .f64_convert_i64_u?, .f64_promote_f32?,
           .i32_reinterpret_f32?, .i64_reinterpret_f64?, .f32_reinterpret_i32?, .f64_reinterpret_i64?,
           .i32_extend8_s?, .i32_extend16_s?, .i64_extend8_s?, .i64_extend16_s?, .i64_extend32_s?,
           .ref_is_null?
        AST::SimpleInstruction.new(opcode)
      when .block?, .loop?
        parse_block_instruction(opcode)
      when .if?
        parse_if_instruction
      when .br?, .br_if?
        label_idx = parse_label_index
        AST::BrInstruction.new(opcode, label_idx)
      when .br_table?
        labels = [] of UInt32
        while !current_is_integer? && !current_is_identifier?
          labels << parse_label_index
        end
        default_label = parse_label_index
        AST::BrTableInstruction.new(labels, default_label)
      when .call?
        func_idx = parse_func_index
        AST::CallInstruction.new(func_idx)
      when .call_indirect?
        expect_lparen
        expect_keyword("type")
        type_idx = parse_u32
        expect_rparen
        AST::CallIndirectInstruction.new(type_idx, 0_u32)
      when .local_get?, .local_set?, .local_tee?
        local_idx = parse_local_index
        AST::VarInstruction.new(opcode, local_idx)
      when .global_get?, .global_set?
        global_idx = parse_global_index
        AST::VarInstruction.new(opcode, global_idx)
      when .table_get?, .table_set?
        table_idx = parse_table_index
        AST::TableInstruction.new(opcode, table_idx)
      when .i32_load?, .i64_load?, .f32_load?, .f64_load?,
           .i32_load8_s?, .i32_load8_u?, .i32_load16_s?, .i32_load16_u?,
           .i64_load8_s?, .i64_load8_u?, .i64_load16_s?, .i64_load16_u?, .i64_load32_s?, .i64_load32_u?,
           .i32_store?, .i64_store?, .f32_store?, .f64_store?,
           .i32_store8?, .i32_store16?, .i64_store8?, .i64_store16?, .i64_store32?
        memarg = parse_memarg
        AST::MemoryInstruction.new(opcode, memarg)
      when .memory_size?, .memory_grow?
        AST::MemorySizeGrowInstruction.new(opcode)
      when .i32_const?
        value = parse_i32
        AST::I32ConstInstruction.new(value)
      when .i64_const?
        value = parse_i64
        AST::I64ConstInstruction.new(value)
      when .f32_const?
        value = parse_f32
        AST::F32ConstInstruction.new(value)
      when .f64_const?
        value = parse_f64
        AST::F64ConstInstruction.new(value)
      when .ref_null?
        ref_type = parse_value_type
        AST::RefNullInstruction.new(ref_type)
      when .ref_func?
        func_idx = parse_func_index
        AST::RefFuncInstruction.new(func_idx)
      else
        raise "Unhandled opcode: #{opcode}"
      end
    end

    # Parse FC-prefixed instruction
    private def parse_instruction_for_fc_opcode(fc_opcode : AST::FcOpcode) : AST::Instruction
      case fc_opcode
      when .i32_trunc_sat_f32_s?, .i32_trunc_sat_f32_u?,
           .i32_trunc_sat_f64_s?, .i32_trunc_sat_f64_u?,
           .i64_trunc_sat_f32_s?, .i64_trunc_sat_f32_u?,
           .i64_trunc_sat_f64_s?, .i64_trunc_sat_f64_u?
        # Saturating truncate operations - no parameters
        AST::FcInstruction.new(fc_opcode)
      when .memory_init?
        # memory.init data_idx mem_idx
        data_idx = parse_u32
        mem_idx = if current_is_integer?
                    parse_u32
                  else
                    0_u32
                  end
        AST::MemoryInitInstruction.new(data_idx, mem_idx)
      when .data_drop?
        # data.drop data_idx
        data_idx = parse_u32
        AST::DataDropInstruction.new(data_idx)
      when .memory_copy?
        # memory.copy [dest_mem] [src_mem]
        dest_mem = if current_is_integer?
                     parse_u32
                   else
                     0_u32
                   end
        src_mem = if current_is_integer?
                    parse_u32
                  else
                    0_u32
                  end
        AST::MemoryCopyInstruction.new(dest_mem, src_mem)
      when .memory_fill?
        # memory.fill [mem_idx]
        mem_idx = if current_is_integer?
                    parse_u32
                  else
                    0_u32
                  end
        AST::MemoryFillInstruction.new(mem_idx)
      when .table_init?
        # table.init elem_idx table_idx
        elem_idx = parse_u32
        table_idx = if current_is_integer?
                      parse_u32
                    else
                      0_u32
                    end
        AST::TableInitInstruction.new(elem_idx, table_idx)
      when .elem_drop?
        # elem.drop elem_idx
        elem_idx = parse_u32
        AST::ElemDropInstruction.new(elem_idx)
      when .table_copy?
        # table.copy [dest_table] [src_table]
        dest_table = if current_is_integer?
                       parse_u32
                     else
                       0_u32
                     end
        src_table = if current_is_integer?
                      parse_u32
                    else
                      0_u32
                    end
        AST::TableCopyInstruction.new(dest_table, src_table)
      when .table_grow?
        # table.grow [table_idx]
        table_idx = if current_is_integer?
                      parse_u32
                    else
                      0_u32
                    end
        AST::TableGrowInstruction.new(table_idx)
      when .table_size?
        # table.size [table_idx]
        table_idx = if current_is_integer?
                      parse_u32
                    else
                      0_u32
                    end
        AST::TableSizeInstruction.new(table_idx)
      when .table_fill?
        # table.fill [table_idx]
        table_idx = if current_is_integer?
                      parse_u32
                    else
                      0_u32
                    end
        AST::TableFillInstruction.new(table_idx)
      else
        raise "Unhandled FC opcode: #{fc_opcode}"
      end
    end

    # Parse SIMD instruction (0xFD prefix)
    private def parse_instruction_for_simd_opcode(simd_opcode : AST::SimdOpcode) : AST::Instruction
      if simd_opcode.v128_const?
        AST::SimdConstInstruction.new(parse_v128_const_bytes)
      elsif simd_opcode.i8x16_shuffle?
        lanes = StaticArray(UInt8, 16).new { parse_u32.to_u8 }
        AST::SimdShuffleInstruction.new(lanes)
      elsif simd_opcode.mem_op?
        memarg = parse_memarg(simd_natural_align(simd_opcode))
        AST::SimdMemInstruction.new(simd_opcode, memarg)
      elsif simd_opcode.mem_lane_op?
        memarg = parse_memarg(simd_natural_align(simd_opcode))
        lane = parse_u32.to_u8
        AST::SimdMemLaneInstruction.new(simd_opcode, memarg, lane)
      elsif simd_opcode.lane_op?
        lane = parse_u32.to_u8
        AST::SimdLaneInstruction.new(simd_opcode, lane)
      else
        AST::SimdInstruction.new(simd_opcode)
      end
    end

    private def simd_natural_align(op : AST::SimdOpcode) : UInt32
      case op
      when .v128_load?, .v128_store? then 4_u32
      when .v128_load8x8_s?, .v128_load8x8_u?, .v128_load16x4_s?, .v128_load16x4_u?,
           .v128_load32x2_s?, .v128_load32x2_u?, .v128_load64_splat?, .v128_load64_zero?,
           .v128_load64_lane?, .v128_store64_lane? then 3_u32
      when .v128_load32_splat?, .v128_load32_zero?, .v128_load32_lane?, .v128_store32_lane? then 2_u32
      when .v128_load16_splat?, .v128_load16_lane?, .v128_store16_lane?                     then 1_u32
      else                                                                                       0_u32
      end
    end

    private def parse_v128_const_bytes : StaticArray(UInt8, 16)
      shape = consume_keyword
      bytes = StaticArray(UInt8, 16).new(0_u8)
      case shape
      when "i8x16"
        16.times { |i| bytes[i] = (parse_i32 & 0xFF).to_u8 }
      when "i16x8"
        8.times do |i|
          v = (parse_i32 & 0xFFFF).to_u16
          bytes[i * 2] = (v & 0xFF).to_u8
          bytes[i * 2 + 1] = ((v >> 8) & 0xFF).to_u8
        end
      when "i32x4"
        4.times do |i|
          v = parse_i32.unsafe_as(UInt32)
          4.times { |b| bytes[i * 4 + b] = ((v >> (b * 8)) & 0xFF).to_u8 }
        end
      when "i64x2"
        2.times do |i|
          v = parse_i64.unsafe_as(UInt64)
          8.times { |b| bytes[i * 8 + b] = ((v >> (b * 8)) & 0xFF).to_u8 }
        end
      when "f32x4"
        4.times do |i|
          v = parse_f32.unsafe_as(UInt32)
          4.times { |b| bytes[i * 4 + b] = ((v >> (b * 8)) & 0xFF).to_u8 }
        end
      when "f64x2"
        2.times do |i|
          v = parse_f64.unsafe_as(UInt64)
          8.times { |b| bytes[i * 8 + b] = ((v >> (b * 8)) & 0xFF).to_u8 }
        end
      else
        raise "Unknown v128.const shape: #{shape} at #{@current_token.location}"
      end
      bytes
    end

    # Parse block instruction
    private def parse_block_instruction(opcode : AST::Opcode) : AST::Instruction
      # block $label? blocktype instruction* end
      label = nil
      if current_is_identifier?
        label = consume_identifier
      end

      block_type = parse_block_type

      # Push label scope
      label_scope = {} of String => UInt32
      if label
        label_scope[label] = 0_u32
      end
      @label_names.push(label_scope)

      # Parse body
      body = [] of AST::Instruction
      until current_is_keyword? && @current_token.value == "end"
        body << parse_instruction
      end

      expect_keyword("end")
      @label_names.pop

      AST::BlockInstruction.new(opcode, block_type, body)
    end

    # Parse if instruction
    private def parse_if_instruction : AST::Instruction
      # if $label? blocktype instruction* (else instruction*)? end
      label = nil
      if current_is_identifier?
        label = consume_identifier
      end

      block_type = parse_block_type

      # Push label scope
      label_scope = {} of String => UInt32
      if label
        label_scope[label] = 0_u32
      end
      @label_names.push(label_scope)

      # Parse then body
      then_body = [] of AST::Instruction
      until current_is_keyword? && (@current_token.value == "else" || @current_token.value == "end")
        then_body << parse_instruction
      end

      # Parse else body
      else_body = [] of AST::Instruction
      if current_is_keyword? && @current_token.value == "else"
        consume_keyword # else
        until current_is_keyword? && @current_token.value == "end"
          else_body << parse_instruction
        end
      end

      expect_keyword("end")
      @label_names.pop

      AST::IfInstruction.new(block_type, then_body, else_body)
    end

    # Parse block type
    private def parse_block_type : AST::BlockType
      if current_is_lparen?
        peek = @lexer.peek_token
        if peek.type.keyword? && peek.value == "result"
          expect_lparen
          expect_keyword("result")
          value_type = parse_value_type
          expect_rparen
          AST::BlockType.value(value_type)
        elsif peek.type.keyword? && peek.value == "type"
          expect_lparen
          expect_keyword("type")
          type_idx = parse_u32
          expect_rparen
          AST::BlockType.type_idx(type_idx)
        else
          AST::BlockType.empty
        end
      else
        AST::BlockType.empty
      end
    end

    # Parse memory argument
    private def parse_memarg(default_align : UInt32 = 0_u32) : AST::MemArg
      mem_idx = 0_u32
      if current_is_integer?
        mem_idx = parse_u32
      end
      offset = 0_u64
      align = default_align

      # memarg attributes may appear in any order and may be repeated.
      # If repeated, the last occurrence wins (consistent with typical parsing behavior).
      loop do
        break unless current_is_keyword?

        tok = @current_token.value
        if tok.starts_with?("offset=")
          offset_str = tok[7..].gsub("_", "")
          offset = offset_str.starts_with?("0x") || offset_str.starts_with?("0X") ? offset_str[2..].to_u64(16) : offset_str.to_u64
          advance
          next
        end

        if tok.starts_with?("align=")
          align_str = tok[6..]
          align_value = align_str.to_u32

          # Convert alignment value (bytes) to log2 encoding used by the binary format.
          # WebAssembly requires alignment to be a power of two; reject invalid values.
          if align_value == 0_u32 || (align_value & (align_value - 1_u32)) != 0_u32
            raise Error::ParseError.new("Invalid memarg align=#{align_value} (must be power-of-two)")
          end

          align = Math.log2(align_value).to_u32
          advance
          next
        end

        break
      end

      AST::MemArg.new(align, offset, mem_idx)
    end

    # Parse table type
    private def parse_table_type : Types::TableType
      limits = parse_limits
      elem_type = parse_value_type
      Types::TableType.new(limits, elem_type)
    end

    # Parse memory type
    private def parse_mem_type : Types::MemType
      limits = parse_limits
      Types::MemType.new(limits)
    end

    # Parse global type
    private def parse_global_type : Types::GlobalType
      mutable = false
      value_type = nil

      if current_is_lparen?
        expect_lparen
        expect_keyword("mut")
        value_type = parse_value_type
        expect_rparen
        mutable = true
      else
        value_type = parse_value_type
      end

      Types::GlobalType.new(value_type, mutable)
    end

    # Parse limits
    private def parse_limits : Types::Limits
      min = parse_u32
      max = nil
      if current_is_integer?
        max = parse_u32
      end
      Types::Limits.new(min, max)
    end

    # Parse value type
    private def parse_value_type : Types::ValueType
      keyword = expect_keyword
      case keyword
      when "i32"       then Types::ValueType::I32
      when "i64"       then Types::ValueType::I64
      when "f32"       then Types::ValueType::F32
      when "f64"       then Types::ValueType::F64
      when "funcref"   then Types::ValueType::FuncRef
      when "externref" then Types::ValueType::ExternRef
      else                  raise "Unknown value type: #{keyword}"
      end
    end

    # Parse index (can be numeric or symbolic name)
    private def parse_index(kind : Types::ExternalKind) : UInt32
      if current_is_identifier?
        name = consume_identifier
        case kind
        when .function? then @func_names[name]? || raise "Unknown function: #{name}"
        when .table?    then @table_names[name]? || raise "Unknown table: #{name}"
        when .memory?   then @memory_names[name]? || raise "Unknown memory: #{name}"
        when .global?   then @global_names[name]? || raise "Unknown global: #{name}"
        else                 raise "Unknown export kind"
        end
      else
        parse_u32
      end
    end

    private def parse_func_index : UInt32
      if current_is_identifier?
        name = consume_identifier
        @func_names[name]? || raise "Unknown function: #{name}"
      else
        parse_u32
      end
    end

    private def parse_table_index : UInt32
      if current_is_identifier?
        name = consume_identifier
        @table_names[name]? || raise "Unknown table: #{name}"
      else
        parse_u32
      end
    end

    private def parse_global_index : UInt32
      if current_is_identifier?
        name = consume_identifier
        @global_names[name]? || raise "Unknown global: #{name}"
      else
        parse_u32
      end
    end

    private def parse_local_index : UInt32
      if current_is_identifier?
        name = consume_identifier
        @local_names[name]? || raise "Unknown local: #{name}"
      else
        parse_u32
      end
    end

    private def parse_label_index : UInt32
      if current_is_identifier?
        name = consume_identifier
        # Search label stack from innermost to outermost
        @label_names.reverse_each.with_index do |scope, depth|
          if idx = scope[name]?
            return depth.to_u32
          end
        end
        raise "Unknown label: #{name}"
      else
        parse_u32
      end
    end

    # Parse unsigned 32-bit integer
    private def parse_u32 : UInt32
      value = expect_integer
      parse_integer_value(value).to_u32
    end

    # Parse signed 32-bit integer
    private def parse_i32 : Int32
      value = expect_integer
      parse_integer_value(value).to_i32
    end

    # Parse signed 64-bit integer
    private def parse_i64 : Int64
      value = expect_integer
      parse_integer_value(value).to_i64
    end

    # Parse 32-bit float
    # Note: Accepts both float and integer tokens since hex numbers like 0x10
    # may be lexed as integers when they lack a decimal point or exponent
    private def parse_f32 : Float32
      value = expect_float_or_integer.gsub("_", "")
      if !value.starts_with?("0x") && !value.starts_with?("-0x") && !value.starts_with?("+0x") &&
         !value.starts_with?("0X") && !value.starts_with?("-0X") && !value.starts_with?("+0X") &&
         !value.includes?("nan") && !value.includes?("inf")
        normalized = value.ends_with?('.') ? "#{value}0" : value
        normalized = normalized.gsub(".e", ".0e").gsub(".E", ".0E")
        if f = normalized.to_f32?(strict: false)
          return f
        end
      end
      parse_float_value(value).to_f32
    end

    # Parse 64-bit float
    # Note: Accepts both float and integer tokens since hex numbers like 0x10
    # may be lexed as integers when they lack a decimal point or exponent
    private def parse_f64 : Float64
      value = expect_float_or_integer
      parse_float_value(value).to_f64
    end

    # Parse integer value (handles hex and decimal)
    private def parse_integer_value(value : String) : Int64
      # Remove underscores
      value = value.gsub("_", "")

      if value.starts_with?("0x") || value.starts_with?("-0x") || value.starts_with?("+0x")
        value.to_i64(16)
      else
        value.to_i64
      end
    end

    # Parse float value (handles decimal, hex, and integer inputs)
    private def parse_float_value(value : String) : Float64
      # Remove underscores
      value = value.gsub("_", "")

      case value
      when "nan", "+nan", "-nan"
        Float64::NAN
      when "inf", "+inf"
        Float64::INFINITY
      when "-inf"
        -Float64::INFINITY
      else
        # Handle hex values (0x...)
        if value.starts_with?("0x") || value.starts_with?("-0x") || value.starts_with?("+0x")
          parse_hex_float(value)
        elsif value.includes?('.') || value.includes?('e') || value.includes?('E')
          # Decimal float with decimal point or exponent
          value.to_f64
        else
          # Plain integer (decimal or hex was already handled above)
          value.to_i64.to_f64
        end
      end
    end

    # Parse a hexadecimal floating point literal
    # Format: [+-]?0x[hex_digits].[hex_digits]?p[+-]?[decimal_digits]
    # Example: 0x1.5p+5 = 1.3125 * 2^5 = 42.0
    private def parse_hex_float(value : String) : Float64
      # Determine sign
      sign = 1.0
      if value.starts_with?("-")
        sign = -1.0
        value = value[1..]
      elsif value.starts_with?("+")
        value = value[1..]
      end

      # Remove 0x prefix
      raise "Invalid hex float: missing 0x prefix" unless value.starts_with?("0x") || value.starts_with?("0X")
      value = value[2..]

      # Split into significand and exponent parts
      p_pos = value.index('p') || value.index('P')
      if p_pos
        significand_part = value[0...p_pos]
        exponent_part = value[(p_pos + 1)..]
      else
        significand_part = value
        exponent_part = "0"
      end

      # Parse the significand (integer.fraction in hex)
      significand = 0.0
      if dot_pos = significand_part.index('.')
        int_part = significand_part[0...dot_pos]
        frac_part = significand_part[(dot_pos + 1)..]

        # Parse integer part
        significand = int_part.empty? ? 0.0 : int_part.to_i64(16).to_f64

        # Parse fractional part (each hex digit is worth 1/16, 1/256, etc.)
        frac_value = 0.0
        frac_part.each_char_with_index do |c, i|
          digit_value = c.to_i(16)
          frac_value += digit_value.to_f64 / (16.0 ** (i + 1))
        end
        significand += frac_value
      else
        # No decimal point - just integer hex
        significand = significand_part.to_i64(16).to_f64
      end

      # Parse the exponent (base 2, decimal digits)
      exponent = exponent_part.to_i32

      # Compute final value: sign * significand * 2^exponent
      sign * significand * (2.0 ** exponent)
    end

    # Find or add type to module
    private def find_or_add_type(mod : AST::Module, func_type : Types::FuncType) : UInt32
      # Check if type already exists
      mod.types.each_with_index do |existing_type, idx|
        if existing_type == func_type
          return idx.to_u32
        end
      end

      # Add new type
      mod.types << func_type
      (mod.types.size - 1).to_u32
    end

    # Token checking and consumption
    private def advance
      @current_token = @lexer.next_token
    end

    private def current_is_lparen? : Bool
      @current_token.type.l_paren?
    end

    private def current_is_rparen? : Bool
      @current_token.type.r_paren?
    end

    private def current_is_keyword? : Bool
      @current_token.type.keyword?
    end

    private def current_is_identifier? : Bool
      @current_token.type.identifier?
    end

    private def current_is_integer? : Bool
      @current_token.type.integer?
    end

    private def current_is_string? : Bool
      @current_token.type.string?
    end

    private def current_is_eof? : Bool
      @current_token.type.eof?
    end

    private def expect_lparen
      raise "Expected '(', got #{@current_token.type} at #{@current_token.location}" unless current_is_lparen?
      advance
    end

    private def expect_rparen
      raise "Expected ')', got #{@current_token.type} at #{@current_token.location}" unless current_is_rparen?
      advance
    end

    private def expect_keyword : String
      raise "Expected keyword, got #{@current_token.type} at #{@current_token.location}" unless current_is_keyword?
      value = @current_token.value
      advance
      value
    end

    private def expect_keyword(expected : String)
      keyword = expect_keyword
      raise "Expected '#{expected}', got '#{keyword}' at #{@current_token.location}" unless keyword == expected
    end

    private def expect_integer : String
      raise "Expected integer, got #{@current_token.type} at #{@current_token.location}" unless current_is_integer?
      value = @current_token.value
      advance
      value
    end

    private def expect_float : String
      raise "Expected float, got #{@current_token.type} at #{@current_token.location}" unless @current_token.type.float?
      value = @current_token.value
      advance
      value
    end

    private def expect_float_or_integer : String
      unless @current_token.type.float? || @current_token.type.integer?
        raise "Expected float or integer, got #{@current_token.type} at #{@current_token.location}"
      end
      value = @current_token.value
      advance
      value
    end

    private def expect_string : String
      raise "Expected string, got #{@current_token.type} at #{@current_token.location}" unless current_is_string?
      value = @current_token.value
      advance
      value
    end

    private def consume_keyword : String
      value = @current_token.value
      advance
      value
    end

    private def consume_identifier : String
      value = @current_token.value
      advance
      value
    end

    # Convenience method for parsing WAT `source` directly from a `String`.
    #
    # Creates a `Lexer` and `Parser` internally and returns the parsed `AST::Module`.
    #
    # - `source`: The WAT source text to parse.
    # - `filename`: Optional source filename attached to the parsed `AST::Module`.
    #
    # Raises an exception if the source is not valid WAT.
    #
    # ## Example
    #
    # ```
    # source = "(module (func $add (param i32 i32) (result i32) i32.add))"
    # mod = Awsm::Text::Parser.parse(source)
    # mod.functions.size # => 1
    # ```
    def self.parse(source : String, filename : String? = nil) : AST::Module
      lexer = Lexer.new(source)
      parser = new(lexer, filename)
      parser.parse
    end
  end

  # Exception raised when parsing fails.
  #
  # This exception represents errors encountered while parsing WAT syntax,
  # such as unexpected tokens, unknown instructions, or unresolved names.
  # Error messages include the location in the source where the error occurred.
  #
  # ## Example
  #
  # ```
  # raise Awsm::Text::ParserError.new("Unexpected token at line 1, column 1")
  # ```
  class ParserError < Exception
  end
end
