require "../../spec_helper"

describe "Awsm::Text::Parser" do
  describe "basic module parsing" do
    it "parses an empty module" do
      wat = "(module)"
      mod = Awsm::Text::Parser.parse(wat)

      mod.should be_a(Awsm::AST::Module)
      mod.types.should be_empty
      mod.functions.should be_empty
    end

    it "parses a module with a type definition" do
      wat = <<-WAT
      (module
        (type (func (param i32) (result i32)))
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.types.size.should eq(1)
      func_type = mod.types.func_type(0)
      func_type.params.types.size.should eq(1)
      func_type.params.types[0].should eq(Awsm::Types::ValueType::I32)
      func_type.results.types.size.should eq(1)
      func_type.results.types[0].should eq(Awsm::Types::ValueType::I32)
    end
  end

  describe "function parsing" do
    it "parses a minimal function" do
      wat = <<-WAT
      (module
        (func (result i32)
          i32.const 42
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.functions.size.should eq(1)
      func = mod.functions[0]
      func.body.size.should eq(1)
      func.body[0].should be_a(Awsm::AST::I32ConstInstruction)
      const_instr = func.body[0].as(Awsm::AST::I32ConstInstruction)
      const_instr.value.should eq(42)
    end

    it "parses a function with parameters and locals" do
      wat = <<-WAT
      (module
        (func (param i32 i32) (result i32) (local i32)
          local.get 0
          local.get 1
          i32.add
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.functions.size.should eq(1)
      func = mod.functions[0]

      # Check type was created
      func_type = mod.types.func_type(func.type_idx)
      func_type.params.types.size.should eq(2)
      func_type.results.types.size.should eq(1)

      # Check locals
      func.locals.size.should eq(1)
      func.locals[0].should eq(Awsm::Types::ValueType::I32)

      # Check body
      func.body.size.should eq(3)
      func.body[0].should be_a(Awsm::AST::VarInstruction)
      func.body[1].should be_a(Awsm::AST::VarInstruction)
      func.body[2].should be_a(Awsm::AST::SimpleInstruction)
    end

    it "parses a function with named parameters" do
      wat = <<-WAT
      (module
        (func (param $x i32) (param $y i32) (result i32)
          local.get $x
          local.get $y
          i32.add
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.functions.size.should eq(1)
      func = mod.functions[0]
      func.body.size.should eq(3)

      # Verify named parameters were resolved to indices
      instr0 = func.body[0].as(Awsm::AST::VarInstruction)
      instr0.index.should eq(0)
      instr1 = func.body[1].as(Awsm::AST::VarInstruction)
      instr1.index.should eq(1)
    end

    it "parses a function with inline export" do
      wat = <<-WAT
      (module
        (func (export "add") (param i32 i32) (result i32)
          local.get 0
          local.get 1
          i32.add
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.functions.size.should eq(1)
      mod.exports.size.should eq(1)

      export = mod.exports[0]
      export.name.should eq("add")
      export.kind.function?.should be_true
      export.index.should eq(0)
    end
  end

  describe "instruction parsing" do
    it "parses simple instructions" do
      wat = <<-WAT
      (module
        (func
          i32.const 10
          i32.const 20
          i32.add
          drop
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(4)
      func.body[0].should be_a(Awsm::AST::I32ConstInstruction)
      func.body[1].should be_a(Awsm::AST::I32ConstInstruction)
      func.body[2].should be_a(Awsm::AST::SimpleInstruction)
      func.body[3].should be_a(Awsm::AST::SimpleInstruction)
    end

    it "parses block instructions" do
      wat = <<-WAT
      (module
        (func (result i32)
          block (result i32)
            i32.const 42
          end
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(1)
      func.body[0].should be_a(Awsm::AST::BlockInstruction)

      block = func.body[0].as(Awsm::AST::BlockInstruction)
      block.opcode.block?.should be_true
      block.block_type.should eq(Awsm::AST::BlockType.value(Awsm::Types::ValueType::I32))
      block.body.size.should eq(1)
    end

    it "parses if/else instructions" do
      wat = <<-WAT
      (module
        (func (param i32) (result i32)
          local.get 0
          if (result i32)
            i32.const 1
          else
            i32.const 0
          end
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(2)
      func.body[1].should be_a(Awsm::AST::IfInstruction)

      if_instr = func.body[1].as(Awsm::AST::IfInstruction)
      if_instr.then_body.size.should eq(1)
      if_instr.else_body.size.should eq(1)
    end

    it "parses loop instructions" do
      wat = <<-WAT
      (module
        (func
          loop
            i32.const 1
            br 0
          end
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(1)
      func.body[0].should be_a(Awsm::AST::BlockInstruction)

      loop = func.body[0].as(Awsm::AST::BlockInstruction)
      loop.opcode.loop?.should be_true
    end

    it "parses br instructions" do
      wat = <<-WAT
      (module
        (func
          block
            br 0
          end
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]
      block = func.body[0].as(Awsm::AST::BlockInstruction)

      block.body.size.should eq(1)
      block.body[0].should be_a(Awsm::AST::BrInstruction)

      br = block.body[0].as(Awsm::AST::BrInstruction)
      br.label_idx.should eq(0)
    end

    it "parses call instructions" do
      wat = <<-WAT
      (module
        (func $helper (result i32)
          i32.const 42
        )
        (func (result i32)
          call $helper
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      func1 = mod.functions[1]
      func1.body.size.should eq(1)
      func1.body[0].should be_a(Awsm::AST::CallInstruction)

      call = func1.body[0].as(Awsm::AST::CallInstruction)
      call.func_idx.should eq(0) # $helper is function 0
    end

    it "parses memory instructions" do
      wat = <<-WAT
      (module
        (memory 1)
        (func
          i32.const 0
          i32.load
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(2)
      func.body[1].should be_a(Awsm::AST::MemoryInstruction)
    end

    it "parses float constants" do
      wat = <<-WAT
      (module
        (func
          f32.const 3.14
          f64.const nan
          f32.const inf
          f64.const -inf
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(4)
      func.body[0].should be_a(Awsm::AST::F32ConstInstruction)
      func.body[1].should be_a(Awsm::AST::F64ConstInstruction)
      func.body[2].should be_a(Awsm::AST::F32ConstInstruction)
      func.body[3].should be_a(Awsm::AST::F64ConstInstruction)

      # Check special values
      f64_nan = func.body[1].as(Awsm::AST::F64ConstInstruction)
      f64_nan.value.nan?.should be_true

      f32_inf = func.body[2].as(Awsm::AST::F32ConstInstruction)
      f32_inf.value.infinite?.should eq(1) # Returns 1 for positive infinity

      f64_ninf = func.body[3].as(Awsm::AST::F64ConstInstruction)
      f64_ninf.value.infinite?.should eq(-1) # Returns -1 for negative infinity
    end

    it "parses hex float constants" do
      # 0x1.5p+5 = 1.3125 * 2^5 = 42.0
      # 0x1.fp+3 = (1 + 15/16) * 2^3 = 1.9375 * 8 = 15.5
      # -0x1.0p+0 = -1.0
      # 0x1.8p+1 = 1.5 * 2 = 3.0
      wat = <<-WAT
      (module
        (func
          f64.const 0x1.5p+5
          f32.const 0x1.fp+3
          f64.const -0x1.0p+0
          f32.const 0x1.8p+1
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      func.body.size.should eq(4)

      # 0x1.5p+5 = 42.0
      f64_hex1 = func.body[0].as(Awsm::AST::F64ConstInstruction)
      f64_hex1.value.should be_close(42.0, 0.0001)

      # 0x1.fp+3 = 15.5
      f32_hex = func.body[1].as(Awsm::AST::F32ConstInstruction)
      f32_hex.value.should be_close(15.5, 0.0001)

      # -0x1.0p+0 = -1.0
      f64_hex2 = func.body[2].as(Awsm::AST::F64ConstInstruction)
      f64_hex2.value.should eq(-1.0)

      # 0x1.8p+1 = 3.0
      f32_hex2 = func.body[3].as(Awsm::AST::F32ConstInstruction)
      f32_hex2.value.should eq(3.0)
    end

    it "parses hex float constants with negative exponents" do
      # 0x1.0p-1 = 0.5
      # 0x1.0p-2 = 0.25
      wat = <<-WAT
      (module
        (func
          f64.const 0x1.0p-1
          f64.const 0x1.0p-2
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      f64_1 = func.body[0].as(Awsm::AST::F64ConstInstruction)
      f64_1.value.should eq(0.5)

      f64_2 = func.body[1].as(Awsm::AST::F64ConstInstruction)
      f64_2.value.should eq(0.25)
    end

    it "parses hex float constants without exponent" do
      # 0x10 = 16.0
      # 0x1.8 = 1.5
      wat = <<-WAT
      (module
        (func
          f64.const 0x10
          f64.const 0x1.8
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)
      func = mod.functions[0]

      f64_1 = func.body[0].as(Awsm::AST::F64ConstInstruction)
      f64_1.value.should eq(16.0)

      f64_2 = func.body[1].as(Awsm::AST::F64ConstInstruction)
      f64_2.value.should eq(1.5)
    end
  end

  describe "module components" do
    it "parses imports" do
      wat = <<-WAT
      (module
        (import "env" "log" (func (param i32)))
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.imports.size.should eq(1)
      import = mod.imports[0]
      import.module_name.should eq("env")
      import.name.should eq("log")
      import.descriptor.should eq(Awsm::AST::Import::FunctionImport.new(0_u32))
    end

    it "parses exports" do
      wat = <<-WAT
      (module
        (func (export "add") (param i32 i32) (result i32)
          local.get 0
          local.get 1
          i32.add
        )
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.exports.size.should eq(1)
      export = mod.exports[0]
      export.name.should eq("add")
      export.kind.function?.should be_true
    end

    it "parses memory" do
      wat = <<-WAT
      (module
        (memory 1 10)
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.memories.size.should eq(1)
      mem = mod.memories[0]
      mem.limits.min.should eq(1)
      mem.limits.max.should eq(10)
    end

    it "parses tables" do
      wat = <<-WAT
      (module
        (table 5 10 funcref)
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.tables.size.should eq(1)
      table = mod.tables[0].table_type
      table.limits.min.should eq(5)
      table.limits.max.should eq(10)
      table.elem_type.func_ref?.should be_true
    end

    it "parses globals" do
      wat = <<-WAT
      (module
        (global (mut i32) (i32.const 0))
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.globals.size.should eq(1)
      global = mod.globals[0]
      global.global_type.mutable.should be_true
      global.global_type.value_type.i32?.should be_true
      global.init.size.should eq(1)
    end

    it "parses data segments" do
      wat = <<-WAT
      (module
        (memory 1)
        (data (i32.const 0) "hello")
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.data.size.should eq(1)
      data = mod.data[0]
      data.mode.active?.should be_true
      String.new(data.init).should eq("hello")
    end

    it "parses element segments" do
      wat = <<-WAT
      (module
        (table 10 funcref)
        (func)
        (func)
        (elem (i32.const 0) func 0 1)
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.elements.size.should eq(1)
      elem = mod.elements[0]
      elem.mode.active?.should be_true
      elem.init.size.should eq(2)
    end

    it "parses start function" do
      wat = <<-WAT
      (module
        (func)
        (start 0)
      )
      WAT

      mod = Awsm::Text::Parser.parse(wat)

      mod.start.should eq(0)
    end
  end

  describe "roundtrip with printer" do
    it "can parse and print a simple module" do
      original_wat = <<-WAT
      (module
        (func (param i32) (result i32)
          local.get 0
          i32.const 1
          i32.add
        )
      )
      WAT

      # Parse
      mod = Awsm::Text::Parser.parse(original_wat)

      # Print
      printed_wat = Awsm::Text::Printer.print(mod)

      # Parse again
      mod2 = Awsm::Text::Parser.parse(printed_wat)

      # Should have same structure
      mod2.functions.size.should eq(mod.functions.size)
      mod2.types.size.should eq(mod.types.size)
    end

    it "roundtrips with binary format" do
      # Read binary
      original_bytes = File.read("spec/fixtures/hello.wasm")

      # Parse binary to AST
      mod = Awsm::Binary::Parser.parse(original_bytes.to_slice)

      # Print to WAT
      wat = Awsm::Text::Printer.print(mod)

      # Parse WAT back to AST
      mod2 = Awsm::Text::Parser.parse(wat)

      # Encode to binary
      encoded_bytes = Awsm::Binary::Encoder.encode(mod2)

      # Should be identical to original
      encoded_bytes.should eq(original_bytes.to_slice)
    end
  end
end
