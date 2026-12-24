require "../../spec_helper"

describe "Awsm::Text::Printer" do
  describe "basic module printing" do
    it "prints an empty module" do
      mod = Awsm::AST::Module.new
      wat = Awsm::Text::Printer.print(mod)

      wat.should eq("(module)")
    end

    it "prints a minimal function" do
      mod = Awsm::AST::Module.new

      # Add function type: [] -> [i32]
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([] of Awsm::Types::ValueType),
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32])
      )
      mod.types << func_type

      # Add function with i32.const 42
      func = Awsm::AST::Function.new(
        type_idx: 0_u32,
        locals: [] of Awsm::Types::ValueType,
        body: [Awsm::AST::I32ConstInstruction.new(42)] of Awsm::AST::Instruction
      )
      mod.functions << func

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("(module")
      wat.should contain("(type (;0;) (func (result i32)))")
      wat.should contain("(func (;0;) (type 0)")
      wat.should contain("i32.const 42")
    end
  end

  describe "instruction printing" do
    it "prints simple instructions" do
      mod = Awsm::AST::Module.new
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([] of Awsm::Types::ValueType),
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32])
      )
      mod.types << func_type

      # Function with multiple instructions
      func = Awsm::AST::Function.new(
        type_idx: 0_u32,
        locals: [] of Awsm::Types::ValueType,
        body: [
          Awsm::AST::I32ConstInstruction.new(10),
          Awsm::AST::I32ConstInstruction.new(32),
          Awsm::AST::SimpleInstruction.new(Awsm::AST::Opcode::I32Add),
        ] of Awsm::AST::Instruction
      )
      mod.functions << func

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("i32.const 10")
      wat.should contain("i32.const 32")
      wat.should contain("i32.add")
    end

    it "prints block instructions" do
      mod = Awsm::AST::Module.new
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([] of Awsm::Types::ValueType),
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32])
      )
      mod.types << func_type

      # Function with block
      func = Awsm::AST::Function.new(
        type_idx: 0_u32,
        locals: [] of Awsm::Types::ValueType,
        body: [
          Awsm::AST::BlockInstruction.new(
            Awsm::AST::Opcode::Block,
            Awsm::AST::BlockType.value(Awsm::Types::ValueType::I32),
            [Awsm::AST::I32ConstInstruction.new(42)] of Awsm::AST::Instruction
          ),
        ] of Awsm::AST::Instruction
      )
      mod.functions << func

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("block (result i32)")
      wat.should contain("i32.const 42")
      wat.should contain("end")
    end

    it "prints if/else instructions" do
      mod = Awsm::AST::Module.new
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32]),
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32])
      )
      mod.types << func_type

      # Function with if/else
      func = Awsm::AST::Function.new(
        type_idx: 0_u32,
        locals: [] of Awsm::Types::ValueType,
        body: [
          Awsm::AST::VarInstruction.new(Awsm::AST::Opcode::LocalGet, 0_u32),
          Awsm::AST::IfInstruction.new(
            Awsm::AST::BlockType.value(Awsm::Types::ValueType::I32),
            [Awsm::AST::I32ConstInstruction.new(1)] of Awsm::AST::Instruction,
            [Awsm::AST::I32ConstInstruction.new(0)] of Awsm::AST::Instruction
          ),
        ] of Awsm::AST::Instruction
      )
      mod.functions << func

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("local.get 0")
      wat.should contain("if (result i32)")
      wat.should contain("i32.const 1")
      wat.should contain("else")
      wat.should contain("i32.const 0")
      wat.should contain("end")
    end
  end

  describe "module components" do
    it "prints exports" do
      mod = Awsm::AST::Module.new
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([] of Awsm::Types::ValueType),
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32])
      )
      mod.types << func_type

      func = Awsm::AST::Function.new(
        type_idx: 0_u32,
        locals: [] of Awsm::Types::ValueType,
        body: [Awsm::AST::I32ConstInstruction.new(42)] of Awsm::AST::Instruction
      )
      mod.functions << func

      # Export the function
      export = Awsm::AST::Export.new("answer", Awsm::Types::ExternalKind::Function, 0_u32)
      mod.exports << export

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("(export \"answer\" (func 0))")
    end

    it "prints imports" do
      mod = Awsm::AST::Module.new

      # Function type
      func_type = Awsm::Types::FuncType.new(
        Awsm::Types::ResultType.new([Awsm::Types::ValueType::I32]),
        Awsm::Types::ResultType.new([] of Awsm::Types::ValueType)
      )
      mod.types << func_type

      # Import a function
      import = Awsm::AST::Import.new(
        "env",
        "log",
        Awsm::AST::Import::FunctionImport.new(0_u32)
      )
      mod.imports << import

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("(import \"env\" \"log\" (func (type 0)))")
    end

    it "prints memory" do
      mod = Awsm::AST::Module.new

      # Add memory with min=1, max=10
      memory = Awsm::Types::MemType.new(Awsm::Types::Limits.new(1_u32, 10_u32))
      mod.memories << memory

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("(memory (;0;) 1 10)")
    end

    it "prints globals" do
      mod = Awsm::AST::Module.new

      # Mutable global initialized to 0
      global = Awsm::AST::Global.new(
        Awsm::Types::GlobalType.new(Awsm::Types::ValueType::I32, true),
        [Awsm::AST::I32ConstInstruction.new(0)] of Awsm::AST::Instruction
      )
      mod.globals << global

      wat = Awsm::Text::Printer.print(mod)

      wat.should contain("(global (;0;) (mut i32) i32.const 0)")
    end
  end

  describe "roundtrip with binary" do
    it "can print a module parsed from binary" do
      # Read an existing WASM file
      original_bytes = File.read("spec/fixtures/hello.wasm")

      # Parse it
      mod = Awsm::Binary::Parser.parse(original_bytes.to_slice)

      # Print to WAT
      wat = Awsm::Text::Printer.print(mod)

      # Should contain module structure
      wat.should contain("(module")
      wat.should contain(")")
    end
  end

  it "writes string literals" do
    String.build { |io| Awsm::Text::Printer.string(io, "a\"\\\n\u{e9}".to_slice) }.should eq(%("a\\"\\\\\\0a\\c3\\a9"))
  end

  it "writes the contents of type definitions" do
    mod = Awsm::Text::Parser.parse("(module (type (sub (struct))) (type (sub final 0 (struct (field i32)))) (type (func (param i32))))")
    mod.types.map { |type| String.build { |io| Awsm::Text::Printer.new(io).type_definition(type) } }.should eq(
      ["(sub (struct))", "(sub final 0 (struct (field i32)))", "(func (param i32))"])
  end
end
