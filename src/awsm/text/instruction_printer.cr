module Awsm::Text
  # :nodoc:
  # Writes instruction sequences, one instruction per line or all on one.
  #
  # Blocks are kept on an explicit stack rather than recursed into, so nesting
  # depth is not limited by the native stack.
  class InstructionPrinter
    # Blocks nested deeper than this are not indented further, which keeps the
    # output from growing quadratically with the depth.
    private MAX_INDENT = 40

    # A block being printed: the rest of it and, for the `then` branch of an
    # `if`, the `else` branch.
    private class Frame
      getter else_body : AST::Expression?
      @position = 0

      def initialize(@body : AST::Expression, @else_body = nil)
      end

      def next_instruction : AST::Instruction?
        @body[@position]?.tap { @position += 1 }
      end
    end

    def initialize(@io : IO, @indent : String)
    end

    # Writes every instruction on a line of its own, indented by *depth* levels.
    def lines(body : AST::Expression, depth : Int32) : Nil
      print(body) do |level|
        @io << '\n'
        Math.min(depth + level, MAX_INDENT).times { @io << @indent }
      end
    end

    # Writes all instructions with a space before each.
    def inline(body : AST::Expression) : Nil
      print(body) { @io << ' ' }
    end

    # Yields the nesting level before writing each instruction.
    private def print(body : AST::Expression, & : Int32 ->) : Nil
      frames = [Frame.new(body)]
      loop do
        frame = frames.last
        level = frames.size - 1
        if instruction = frame.next_instruction
          yield level
          @io << instruction.name
          immediates(instruction)
          case instruction
          when AST::BlockInstruction, AST::TryTableInstruction then frames << Frame.new(instruction.body)
          when AST::IfInstruction                              then frames << Frame.new(instruction.then_body, instruction.else_body)
          end
        else
          frames.pop
          break if frames.empty?
          yield level - 1
          if (else_body = frame.else_body) && !else_body.empty?
            @io << "else"
            frames << Frame.new(else_body)
          else
            @io << "end"
          end
        end
      end
    end

    private def immediates(instruction : AST::Instruction) : Nil
      case instruction
      when AST::SimpleInstruction, AST::FcInstruction, AST::GcSimpleInstruction, AST::SimdInstruction,
           AST::AtomicPauseInstruction, AST::PublishInstruction
        # No immediates
      when AST::VarInstruction                                    then operands(instruction.index)
      when AST::I32ConstInstruction, AST::I64ConstInstruction     then operands(instruction.value)
      when AST::F32ConstInstruction, AST::F64ConstInstruction     then operands(float(instruction.value))
      when AST::BlockInstruction, AST::IfInstruction              then block_type(instruction.block_type)
      when AST::BrInstruction                                     then operands(instruction.label_idx)
      when AST::CallInstruction, AST::ReturnCallInstruction       then operands(instruction.func_idx)
      when AST::CallRefInstruction, AST::ReturnCallRefInstruction then operands(instruction.type_idx)
      when AST::MemoryInstruction                                 then memarg(instruction.memarg, instruction.opcode.access_size)
      when AST::RefNullInstruction                                then operands(instruction.heap_type)
      when AST::RefFuncInstruction                                then operands(instruction.func_idx)
      when AST::ThrowInstruction                                  then operands(instruction.tag_idx)
      when AST::CallIndirectInstruction, AST::ReturnCallIndirectInstruction
        operands(instruction.table_idx) unless instruction.table_idx == 0
        @io << " (type " << instruction.type_idx << ')'
      when AST::BrTableInstruction
        instruction.labels.each { |label| operands(label) }
        operands(instruction.default_label)
      when AST::SelectTypedInstruction
        @io << " (result"
        instruction.types.each { |type| operands(type) }
        @io << ')'
      when AST::TryTableInstruction
        block_type(instruction.block_type)
        instruction.catches.each { |clause| catch_clause(clause) }
      else
        prefixed_immediates(instruction)
      end
    end

    private def prefixed_immediates(instruction : AST::Instruction) : Nil
      case instruction
      when AST::TableInstruction, AST::TableGrowInstruction, AST::TableSizeInstruction, AST::TableFillInstruction
        operands(instruction.table_idx) unless instruction.table_idx == 0
      when AST::MemorySizeGrowInstruction, AST::MemoryFillInstruction
        operands(instruction.mem_idx) unless instruction.mem_idx == 0
      when AST::MemoryInitInstruction
        operands(instruction.mem_idx) unless instruction.mem_idx == 0
        operands(instruction.data_idx)
      when AST::TableInitInstruction
        operands(instruction.table_idx) unless instruction.table_idx == 0
        operands(instruction.elem_idx)
      when AST::DataDropInstruction then operands(instruction.data_idx)
      when AST::ElemDropInstruction then operands(instruction.elem_idx)
      when AST::MemoryCopyInstruction
        operands(instruction.dest_mem, instruction.src_mem) unless instruction.dest_mem == 0 && instruction.src_mem == 0
      when AST::TableCopyInstruction
        operands(instruction.dest_table, instruction.src_table) unless instruction.dest_table == 0 && instruction.src_table == 0
      when AST::GcTypeInstruction          then operands(instruction.type_idx)
      when AST::GcStructFieldInstruction   then operands(instruction.type_idx, instruction.field_idx)
      when AST::GcArrayNewFixedInstruction then operands(instruction.type_idx, instruction.count)
      when AST::GcArraySegInstruction      then operands(instruction.type_idx, instruction.seg_idx)
      when AST::GcArrayCopyInstruction     then operands(instruction.dst_type_idx, instruction.src_type_idx)
      when AST::GcRefCastInstruction       then operands(instruction.ref_type)
      when AST::GcBrOnCastInstruction
        operands(instruction.label_idx, instruction.source_type, instruction.target_type)
      when AST::SimdConstInstruction
        @io << " i8x16"
        instruction.bytes.each { |byte| operands(byte) }
      when AST::SimdShuffleInstruction then instruction.lanes.each { |lane| operands(lane) }
      when AST::SimdLaneInstruction    then operands(instruction.lane)
      when AST::SimdMemInstruction     then memarg(instruction.memarg, instruction.simd_opcode.access_size)
      when AST::AtomicMemInstruction   then memarg(instruction.memarg, instruction.atomic_opcode.access_size, instruction.ordering)
      when AST::AtomicFenceInstruction then operands(instruction.ordering.to_wat) unless instruction.ordering.seq_cst?
      when AST::WaitQueueInstruction
        operands(instruction.index) if instruction.wait_opcode.place
        operands(instruction.field_idx) if instruction.wait_opcode.struct_wait?
      when AST::AtomicObjectInstruction
        operands(instruction.ordering.to_wat, instruction.index)
        operands(instruction.field_idx) if instruction.object_opcode.place.struct?
      when AST::SimdMemLaneInstruction
        memarg(instruction.memarg, instruction.simd_opcode.access_size)
        operands(instruction.lane)
      else
        raise Error::ValidationError.new("Cannot print instruction #{instruction.name}")
      end
    end

    private def operands(*values) : Nil
      values.each { |value| @io << ' ' << value }
    end

    private def block_type(type : AST::BlockType) : Nil
      type.value_type.try { |result| @io << " (result " << result << ')' }
      type.type_index.try { |index| @io << " (type " << index << ')' }
    end

    private def catch_clause(clause : AST::CatchClause) : Nil
      @io << " (" << clause.kind.to_wat
      clause.tag_idx.try { |tag| operands(tag) }
      operands(clause.label_idx)
      @io << ')'
    end

    private def memarg(memarg : AST::MemArg, natural : Int32?, ordering : AST::MemoryOrdering? = nil) : Nil
      operands(memarg.mem_idx) unless memarg.mem_idx == 0
      operands(ordering.to_wat) if ordering
      @io << " offset=" << memarg.offset unless memarg.offset == 0
      align = 1_u64 << memarg.align
      @io << " align=" << align unless align == natural
    end

    # Text that reads back as exactly *value*, including the payload of a NaN.
    private def float(value : Float32 | Float64) : String
      bits, fraction_bits = case value
                            in Float32 then {value.unsafe_as(UInt32).to_u64, 23}
                            in Float64 then {value.unsafe_as(UInt64), 52}
                            end
      return value.to_s if value.finite?
      sign = value.sign_bit < 0 ? "-" : ""
      return "#{sign}inf" if value.infinite?
      "#{sign}nan:0x#{(bits & ((1_u64 << fraction_bits) - 1)).to_s(16)}"
    end
  end
end
