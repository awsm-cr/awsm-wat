require "./type_parser"
require "./label_scope"

module Awsm::Text
  # :nodoc:
  # Parses instruction sequences.
  #
  # Nesting is tracked on an explicit stack rather than by recursion, so that
  # deeply nested input cannot exhaust the native stack.
  class InstructionParser
    # A construct whose end has not been reached.
    private class Frame
      enum Kind
        # `block … end`
        Flat
        # `if … end`, before and after its `else`
        FlatThen
        FlatElse
        # `(block …)`
        Folded
        # `(instruction …)`
        Plain
        # `(if …`, before, inside and after its `then`, and the same for `else`
        FoldedCondition
        FoldedThen
        FoldedThenDone
        FoldedElse
        FoldedElseDone
      end

      property kind : Kind
      # Where the finished instruction goes.
      getter target : AST::Expression
      # Where instructions inside the construct go.
      property body : AST::Expression
      getter label : TokenStream::Binding = TokenStream::Binding.new
      getter then_body = AST::Expression.new
      getter else_body = AST::Expression.new

      # A plain instruction, whose immediates have been read already.
      @instruction : AST::Instruction?

      def initialize(@kind, @target, @body, instruction : AST::Instruction)
        @instruction = instruction
        @opcode = instruction.opcode
        @block_type = AST::BlockType.empty
      end

      def initialize(@kind, @target, @opcode : AST::Opcode, @label, @block_type : AST::BlockType,
                     @catches : Array(AST::CatchClause)? = nil)
        @body = @kind.folded_condition? ? @target : @then_body
      end

      # The finished instruction.
      def instruction : AST::Instruction
        if instruction = @instruction
          instruction
        elsif @opcode.if?
          AST::IfInstruction.new(@block_type, @then_body, @else_body)
        elsif catches = @catches
          AST::TryTableInstruction.new(@block_type, catches, @then_body)
        else
          AST::BlockInstruction.new(@opcode, @block_type, @then_body)
        end
      end
    end

    # Mnemonics of plain instructions, and `select`.
    private MNEMONICS = begin
      names = {} of String => AST::Opcode | AST::FcOpcode | AST::GcOpcode | AST::SimdOpcode | AST::AtomicOpcode | AST::AtomicObjectOpcode | AST::WaitQueueOpcode
      {AST::Opcode, AST::FcOpcode, AST::GcOpcode, AST::SimdOpcode, AST::AtomicOpcode, AST::AtomicObjectOpcode, AST::WaitQueueOpcode}.each do |type|
        type.each { |opcode| type.from_name(opcode.to_name).try { |canonical| names[opcode.to_name] = canonical } }
      end
      names
    end

    @frames = [] of Frame
    @locals : NameSpace

    def initialize(@tokens : TokenStream, @names : ModuleNames, @types : TypeParser)
      @locals = NameSpace.new(@tokens, "local")
      @labels = LabelScope.new(@tokens)
    end

    # Makes *locals* the names that `local.get` and the like refer to. Yields the
    # labels of the function, whose names stay until the next one.
    def with_locals(@locals : NameSpace, & : LabelScope ->) : Nil
      @labels.restart
      yield @labels
    ensure
      @locals = NameSpace.new(@tokens, "local")
    end

    # Reads instructions up to a closing parenthesis, which is not consumed,
    # or the end of the source.
    def expression : AST::Expression
      result = AST::Expression.new
      read(result) { false }
      result
    end

    # Reads exactly one instruction in parentheses, including its operands.
    def folded_instruction : AST::Expression
      @tokens.unexpected unless @tokens.peek.kind.left_paren?
      result = AST::Expression.new
      read(result) { true }
      result
    end

    # Appends instructions to *result* until all constructs are closed and the
    # block returns `true`.
    private def read(result : AST::Expression, & : -> Bool) : Nil
      loop do
        body = @frames.last?.try(&.body) || result
        token = @tokens.peek
        case token.kind
        when .atom?        then flat(body)
        when .left_paren?  then open(body)
        when .right_paren? then @frames.empty? ? break : close
        when .annotation?
          branch_hint
          next
        else
          @tokens.unexpected unless @frames.empty? && token.kind.end_of_file?
          break
        end
        break if @frames.empty? && yield
      end
    ensure
      @frames.clear
      @labels.clear
    end

    # Checks a `(@metadata.code.branch_hint …)`, which belongs to the branch after it.
    # Nothing is done with it, since there is no place for it in the syntax tree.
    private def branch_hint : Nil
      token = @tokens.next
      @tokens.unexpected(token) unless token.text == "metadata.code.branch_hint"
      value = @tokens.strings
      @tokens.fail("a branch hint must be \"\\00\" or \"\\01\"", token) unless value.size == 1 && value[0] <= 1
      @tokens.close
      @tokens.fail("duplicate annotation #{token}", token) if @tokens.annotation?(token.text)
      return if {"br_if", "if"}.any? { |branch| @tokens.opening?(branch) || @tokens.peek.atom?(branch) }
      @tokens.fail("invalid target of #{token}, which is not a branch", token)
    end

    # Reads an instruction or part of one that is not in parentheses.
    private def flat(body : AST::Expression) : Nil
      check_accepts_instructions
      token = @tokens.keyword_token
      case token.text
      when "block", "loop", "try_table" then push(block(Frame::Kind::Flat, body, token))
      when "if"                         then push(block(Frame::Kind::FlatThen, body, token))
      when "else"
        frame = @frames.last?
        @tokens.unexpected(token) unless frame && frame.kind.flat_then?
        check_label(frame)
        frame.kind = :flat_else
        frame.body = frame.else_body
      when "end"
        frame = @frames.last?
        @tokens.unexpected(token) unless frame && (frame.kind.flat? || frame.kind.flat_then? || frame.kind.flat_else?)
        check_label(frame)
        @labels.pop
        finish
      else
        body << plain(token)
      end
    end

    # Operands of a folded `if` have to be in parentheses, and nothing but
    # `else` can follow its `then`.
    private def check_accepts_instructions : Nil
      return unless frame = @frames.last?
      case frame.kind
      when .folded_condition?, .folded_then_done?, .folded_else_done? then @tokens.unexpected
      end
    end

    # Reads the start of an instruction in parentheses.
    private def open(body : AST::Expression) : Nil
      @tokens.next
      token = @tokens.keyword_token
      frame = @frames.last?
      case frame.try(&.kind)
      when Nil # A sequence of instructions
      when .folded_condition?
        return branch(frame.not_nil!, :folded_then, frame.not_nil!.then_body) if token.text == "then"
      when .folded_then_done?
        @tokens.unexpected(token) unless token.text == "else"
        return branch(frame.not_nil!, :folded_else, frame.not_nil!.else_body)
      when .folded_else_done?
        @tokens.unexpected(token)
      end

      case token.text
      when "block", "loop", "try_table" then push(block(Frame::Kind::Folded, body, token))
      when "if"                         then @frames << block(Frame::Kind::FoldedCondition, body, token)
      else                                   @frames << Frame.new(Frame::Kind::Plain, body, body, plain(token))
      end
    end

    # Enters the `then` or `else` of a folded `if`. Only they can see its label.
    private def branch(frame : Frame, kind : Frame::Kind, body : AST::Expression) : Nil
      frame.kind = kind
      frame.body = body
      @labels.push(frame.label)
    end

    # Handles the closing parenthesis of the innermost construct.
    private def close : Nil
      frame = @frames.last
      case frame.kind
      in .flat?, .flat_then?, .flat_else?, .folded_condition? then @tokens.unexpected
      in .folded_then?
        frame.kind = :folded_then_done
        @labels.pop
      in .folded_else?
        frame.kind = :folded_else_done
        @labels.pop
      in .folded?
        @labels.pop
        finish
      in .plain?, .folded_then_done?, .folded_else_done? then finish
      end
      @tokens.next
    end

    private def push(frame : Frame) : Nil
      @labels.push(frame.label)
      @frames << frame
    end

    private def finish : Nil
      frame = @frames.pop
      frame.target << frame.instruction
    end

    # Reads the label, type and `catch` clauses of a block. Its label is not
    # visible to the clauses.
    private def block(kind : Frame::Kind, target : AST::Expression, keyword : Token) : Frame
      opcode = AST::Opcode.from_name(keyword.text).not_nil!
      label = @tokens.binding
      type = @types.block_type
      catches = catch_clauses if opcode.try_table?
      Frame.new(kind, target, opcode, label, type, catches)
    end

    private def catch_clauses : Array(AST::CatchClause)
      clauses = [] of AST::CatchClause
      while kind = AST::CatchClause::Kind.values.find { |candidate| @tokens.open?(candidate.to_wat) }
        tag = kind.catch? || kind.catch_ref? ? @names.tag.index : nil
        clauses << AST::CatchClause.new(kind, @labels.index, tag)
        @tokens.close
      end
      clauses
    end

    # Reads the label that may be repeated after `else` and `end`.
    private def check_label(frame : Frame) : Nil
      return unless id = @tokens.id?
      @tokens.fail("mismatching label #{id}", id) unless frame.label.id.try(&.text) == id.text
    end

    # Reads the immediates of the instruction named by *token*.
    private def plain(token : Token) : AST::Instruction
      case token.text
      when "select" then return select_instruction
      when "ref.test", "ref.cast"
        type = @types.ref_type.ref_type!
        opcode = if token.text == "ref.test"
                   type.nullable? ? AST::GcOpcode::RefTestNull : AST::GcOpcode::RefTest
                 else
                   type.nullable? ? AST::GcOpcode::RefCastNull : AST::GcOpcode::RefCast
                 end
        return AST::GcRefCastInstruction.new(opcode, type.heap_type)
      end
      case opcode = MNEMONICS[token.text]?
      in AST::Opcode             then core(opcode, token)
      in AST::FcOpcode           then bulk(opcode)
      in AST::GcOpcode           then gc(opcode)
      in AST::SimdOpcode         then vector(opcode)
      in AST::AtomicOpcode       then atomic(opcode)
      in AST::AtomicObjectOpcode then atomic_object(opcode)
      in AST::WaitQueueOpcode    then wait_queue(opcode)
      in Nil                     then @tokens.fail("unknown operator #{token}", token)
      end
    end

    private def select_instruction : AST::Instruction
      return AST::SimpleInstruction.new(AST::Opcode::Select) unless @tokens.opening?("result")
      AST::SelectTypedInstruction.new(@types.results)
    end

    private def core(opcode : AST::Opcode, token : Token) : AST::Instruction
      case opcode
      when .i32_const? then AST::I32ConstInstruction.new(@tokens.integer(32).to_u32.unsafe_as(Int32))
      when .i64_const? then AST::I64ConstInstruction.new(@tokens.integer(64).unsafe_as(Int64))
      when .f32_const? then AST::F32ConstInstruction.new(@tokens.f32)
      when .f64_const? then AST::F64ConstInstruction.new(@tokens.f64)
      when .local_get?, .local_set?, .local_tee?
        AST::VarInstruction.new(opcode, @locals.index)
      when .global_get?, .global_set?
        AST::VarInstruction.new(opcode, @names.global.index)
      when .table_get?, .table_set?
        AST::TableInstruction.new(opcode, @names.table.index? || 0_u32)
      when .memory_size?, .memory_grow?
        AST::MemorySizeGrowInstruction.new(opcode, @names.memory.index? || 0_u32)
      when AST::Opcode::I32Load..AST::Opcode::I64Store32
        AST::MemoryInstruction.new(opcode, memarg(opcode))
      when .ref_null? then AST::RefNullInstruction.new(@types.heap_type)
      when .ref_func? then AST::RefFuncInstruction.new(@names.func.index)
      else                 control(opcode, token)
      end
    end

    private def control(opcode : AST::Opcode, token : Token) : AST::Instruction
      case opcode
      when .br?, .br_if?, .br_on_null?, .br_on_non_null?
        AST::BrInstruction.new(opcode, @labels.index)
      when .br_table?
        labels = [@labels.index]
        while label = @labels.index?
          labels << label
        end
        AST::BrTableInstruction.new(labels, labels.pop)
      when .call?            then AST::CallInstruction.new(@names.func.index)
      when .return_call?     then AST::ReturnCallInstruction.new(@names.func.index)
      when .call_ref?        then AST::CallRefInstruction.new(@names.type.index)
      when .return_call_ref? then AST::ReturnCallRefInstruction.new(@names.type.index)
      when .call_indirect?
        table = @names.table.index? || 0_u32
        AST::CallIndirectInstruction.new(@types.type_use.first, table)
      when .return_call_indirect?
        table = @names.table.index? || 0_u32
        AST::ReturnCallIndirectInstruction.new(@types.type_use.first, table)
      when .throw? then AST::ThrowInstruction.new(@names.tag.index)
      when .block?, .loop?, .if?, .else?, .end?, .try_table?
        @tokens.unexpected(token)
      else
        AST::SimpleInstruction.new(opcode)
      end
    end

    private def bulk(opcode : AST::FcOpcode) : AST::Instruction
      case opcode
      when .memory_init?
        memory, segment = optional_then(@names.memory, @names.data)
        AST::MemoryInitInstruction.new(segment, memory)
      when .data_drop?   then AST::DataDropInstruction.new(@names.data.index)
      when .memory_copy? then AST::MemoryCopyInstruction.new(*pair(@names.memory))
      when .memory_fill? then AST::MemoryFillInstruction.new(@names.memory.index? || 0_u32)
      when .table_init?
        table, segment = optional_then(@names.table, @names.elem)
        AST::TableInitInstruction.new(segment, table)
      when .elem_drop?  then AST::ElemDropInstruction.new(@names.elem.index)
      when .table_copy? then AST::TableCopyInstruction.new(*pair(@names.table))
      when .table_grow? then AST::TableGrowInstruction.new(@names.table.index? || 0_u32)
      when .table_size? then AST::TableSizeInstruction.new(@names.table.index? || 0_u32)
      when .table_fill? then AST::TableFillInstruction.new(@names.table.index? || 0_u32)
      else                   AST::FcInstruction.new(opcode)
      end
    end

    # Reads two references, or none, which stands for index 0 twice.
    private def pair(names : NameSpace) : {UInt32, UInt32}
      first = names.index?
      first ? {first, names.index} : {0_u32, 0_u32}
    end

    # Reads a reference to *second*, which one to *first* may precede.
    private def optional_then(first : NameSpace, second : NameSpace) : {UInt32, UInt32}
      index = @tokens.index?(1) ? first.index : 0_u32
      {index, second.index}
    end

    private def gc(opcode : AST::GcOpcode) : AST::Instruction
      types = @names.type
      case opcode
      when .struct_new?, .struct_new_default?, .array_new?, .array_new_default?,
           .array_get?, .array_get_s?, .array_get_u?, .array_set?, .array_fill?
        AST::GcTypeInstruction.new(opcode, types.index)
      when .struct_get?, .struct_get_s?, .struct_get_u?, .struct_set?
        type = types.index
        AST::GcStructFieldInstruction.new(opcode, type, @names.fields(type).index)
      when .array_new_fixed?                   then AST::GcArrayNewFixedInstruction.new(types.index, @tokens.u32)
      when .array_new_data?, .array_init_data? then AST::GcArraySegInstruction.new(opcode, types.index, @names.data.index)
      when .array_new_elem?, .array_init_elem? then AST::GcArraySegInstruction.new(opcode, types.index, @names.elem.index)
      when .array_copy?                        then AST::GcArrayCopyInstruction.new(types.index, types.index)
      when .br_on_cast?, .br_on_cast_fail?
        AST::GcBrOnCastInstruction.new(opcode, @labels.index, @types.ref_type.ref_type!, @types.ref_type.ref_type!)
      else
        AST::GcSimpleInstruction.new(opcode)
      end
    end

    private def vector(opcode : AST::SimdOpcode) : AST::Instruction
      case opcode
      when .v128_const?    then AST::SimdConstInstruction.new(vector_literal)
      when .i8x16_shuffle? then AST::SimdShuffleInstruction.new(StaticArray(UInt8, 16).new { lane })
      when .mem_op?        then AST::SimdMemInstruction.new(opcode, memarg(opcode))
      when .mem_lane_op?
        memarg = memarg(opcode, lane_follows: true)
        AST::SimdMemLaneInstruction.new(opcode, memarg, lane)
      when .lane_op? then AST::SimdLaneInstruction.new(opcode, lane)
      else                AST::SimdInstruction.new(opcode)
      end
    end

    private def atomic(opcode : AST::AtomicOpcode) : AST::Instruction
      case opcode.operation
      when .fence?          then AST::AtomicFenceInstruction.new(memory_ordering? || AST::MemoryOrdering::SeqCst)
      when .pause?          then AST::AtomicPauseInstruction.new
      when .publish?        then AST::PublishInstruction.new
      when .wait?, .notify? then AST::AtomicMemInstruction.new(opcode, memarg(opcode))
      else
        memory = @names.memory.index? || 0_u32
        ordering = memory_ordering?
        AST::AtomicMemInstruction.new(opcode, memarg(opcode, memory), ordering)
      end
    end

    private def wait_queue(opcode : AST::WaitQueueOpcode) : AST::Instruction
      return AST::WaitQueueInstruction.new(opcode) unless place = opcode.place
      case place
      in .global? then AST::WaitQueueInstruction.new(opcode, @names.global.index)
      in .table?  then AST::WaitQueueInstruction.new(opcode, @names.table.index? || 0_u32)
      in .memory? then AST::WaitQueueInstruction.new(opcode, @names.memory.index? || 0_u32)
      in .array?  then AST::WaitQueueInstruction.new(opcode, @names.type.index)
      in .struct?
        type = @names.type.index
        AST::WaitQueueInstruction.new(opcode, type, @names.fields(type).index)
      end
    end

    private def atomic_object(opcode : AST::AtomicObjectOpcode) : AST::Instruction
      ordering = memory_ordering
      case opcode.place
      in .global? then AST::AtomicObjectInstruction.new(opcode, ordering, @names.global.index)
      in .table?  then AST::AtomicObjectInstruction.new(opcode, ordering, @names.table.index? || 0_u32)
      in .array?  then AST::AtomicObjectInstruction.new(opcode, ordering, @names.type.index)
      in .struct?
        type = @names.type.index
        AST::AtomicObjectInstruction.new(opcode, ordering, type, @names.fields(type).index)
      end
    end

    # The tests of the proposal write `acq_rel` where the proposal and other tools
    # have `acqrel`. Both are accepted.
    private def memory_ordering : AST::MemoryOrdering
      memory_ordering? || @tokens.fail("expected a memory ordering: seqcst or acqrel", @tokens.peek)
    end

    private def memory_ordering? : AST::MemoryOrdering?
      return AST::MemoryOrdering::SeqCst if @tokens.keyword?("seqcst")
      AST::MemoryOrdering::AcqRel if @tokens.keyword?("acqrel") || @tokens.keyword?("acq_rel")
    end

    private def lane : UInt8
      token = @tokens.peek
      value = @tokens.u32
      @tokens.fail("lane index out of range", token) if value > UInt8::MAX
      value.to_u8
    end

    # Reads the shape and lanes of a vector.
    private def vector_literal : StaticArray(UInt8, 16)
      shape = @tokens.keyword_token
      io = IO::Memory.new(16)
      case shape.text
      when "i8x16" then 16.times { io.write_byte(@tokens.integer(8).to_u8) }
      when "i16x8" then 8.times { write(io, @tokens.integer(16).to_u16) }
      when "i32x4" then 4.times { write(io, @tokens.integer(32).to_u32) }
      when "i64x2" then 2.times { write(io, @tokens.integer(64)) }
      when "f32x4" then 4.times { write(io, @tokens.f32) }
      when "f64x2" then 2.times { write(io, @tokens.f64) }
      else              @tokens.unexpected(shape)
      end
      bytes = io.to_slice
      StaticArray(UInt8, 16).new { |index| bytes[index] }
    end

    private def write(io : IO, value) : Nil
      io.write_bytes(value, IO::ByteFormat::LittleEndian)
    end

    # Reads the memory, offset and alignment of an access. If a lane index follows, a
    # lone number is that instead of a memory.
    private def memarg(opcode : AST::Opcode | AST::SimdOpcode | AST::AtomicOpcode, lane_follows = false) : AST::MemArg
      following = @tokens.peek(1).text
      lone_number = lane_follows && @tokens.number? && !@tokens.number?(1) &&
                    !following.starts_with?("offset=") && !following.starts_with?("align=")
      memarg(opcode, lone_number ? 0_u32 : @names.memory.index? || 0_u32)
    end

    # Reads the offset and alignment of an access to *memory*.
    private def memarg(opcode : AST::Opcode | AST::SimdOpcode | AST::AtomicOpcode, memory : UInt32) : AST::MemArg
      offset = attribute("offset=") || 0_u64
      align = attribute("align=") || opcode.access_size.not_nil!.to_u64
      unless align.popcount == 1
        @tokens.fail("alignment must be a power of two", @tokens.peek(-1))
      end
      AST::MemArg.new(align.trailing_zeros_count.to_u32, offset, memory)
    end

    private def attribute(prefix : String) : UInt64?
      token = @tokens.peek
      return unless token.kind.atom? && token.text.starts_with?(prefix)
      @tokens.next
      Literals.unsigned?(token.text.lchop(prefix)) || @tokens.fail("malformed or out of range constant #{token}", token)
    end
  end
end
