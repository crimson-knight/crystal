# crystal: strict
require "../../spec_helper"

describe Crystal::MathInterpreter do
  describe "#interpret" do
    it "preserves the width of a single constant" do
      program = top_level_semantic("N = 1_u64").program
      value = Crystal::MathInterpreter.new(program).interpret(parse("N"))
      value.class.should eq(UInt64)
      value.should eq(1_u64)
    end

    it "distinguishes repeated zero and a same-named constant in another namespace" do
      program = top_level_semantic(<<-CRYSTAL).program
        module Left
          N = 0_u64
        end
        module Right
          N = 7_u64
        end
        CRYSTAL
      expression = parse("Left::N + Right::N + Left::N + Right::N")
      Crystal::MathInterpreter.new(program).interpret(expression).should eq(14_u64)
    end

    it "reads shared predecessors again when a new evaluation starts" do
      program = top_level_semantic("A = 2_u64\nB = A + A\nC = A + B").program
      interpreter = Crystal::MathInterpreter.new(program)
      expression = parse("B + C + B")
      interpreter.interpret(expression).should eq(14_u64)
      program.types["A"].as(Crystal::Const).value = Crystal::NumberLiteral.new(3_u64)
      interpreter.interpret(expression).should eq(21_u64)
    end

    it "uses the computed count for a static array" do
      assert_type(<<-CRYSTAL, inject_primitives: true) { static_array_of(char, 8_u8) }
        FIRST = 2_u8
        SECOND = FIRST + FIRST
        SIZE = SECOND + SECOND
        array = uninitialized Char[SIZE]
        array
        CRYSTAL
    end

    it "evaluates a repeated macro result in an enum" do
      run(<<-CRYSTAL).to_u64.should eq(4_u64)
        macro observed
          2
        end

        N = observed

        enum Width : UInt64
          Double = N + N
        end

        Width::Double.value
        CRYSTAL
    end

    it "expands the shared macro once and retains the enum's numeric width" do
      source = <<-'CRYSTAL'
        macro observed
          {{ puts "evaluated" }}
          2
        end

        INPUT = observed

        enum Width : UInt64
          Double = INPUT + INPUT
        end
        CRYSTAL
      program = Crystal::Program.new
      printed = String.build do |output|
        program.stdout = output
        program.top_level_semantic(program.normalize(parse(source)))
      end
      printed.should eq("evaluated\n")
      width = program.types["Width"].as(Crystal::EnumType)
      literal = width.types["Double"].as(Crystal::Const).value.as(Crystal::NumberLiteral)
      literal.value.should eq("4")
      literal.kind.should eq(Crystal::NumberKind::U64)
    end

    context "at the boundary of the requested integer width" do
      it "interprets the same constant for independent UInt16 and UInt8 targets" do
        program = top_level_semantic("N = 255").program
        path = parse("N")
        wide = Crystal::MathInterpreter.new(program, target_type: program.uint16).interpret(path)
        wide.class.should eq(UInt16)
        wide.should eq(255_u16)
        narrow = Crystal::MathInterpreter.new(program, target_type: program.uint8).interpret(path)
        narrow.class.should eq(UInt8)
        narrow.should eq(255_u8)
      end
    end

    context "just past the boundary of the requested integer width" do
      it "rejects the first out-of-range value on a second interpretation" do
        program = top_level_semantic("LIMIT = 256").program
        path = parse("LIMIT")
        Crystal::MathInterpreter.new(program, target_type: program.uint16).interpret(path).should eq(256_u16)
        expect_raises(Crystal::TypeException, "invalid UInt8: 256") do
          Crystal::MathInterpreter.new(program, target_type: program.uint8).interpret(path)
        end
      end

      it "refuses a value that the preceding wider enum accepted" do
        assert_error <<-CRYSTAL, "invalid UInt8: 256"
          N = 256
          enum Wide : UInt16
            First = N
          end
          enum Narrow : UInt8
            First = N
          end
          CRYSTAL
      end

      it "preserves overflow when doubling the last UInt64 power of two" do
        assert_error <<-CRYSTAL, "Arithmetic overflow"
          HIGH = 9223372036854775808_u64
          enum Width : UInt64
            Double = HIGH + HIGH
          end
          CRYSTAL
      end
    end

    it "rejects a missing constant" do
      expect_raises(Crystal::TypeException, "undefined constant Missing") do
        Crystal::MathInterpreter.new(Crystal::Program.new).interpret(parse("Missing"))
      end
    end

    it "retains the diagnostic for a constant that refers to itself" do
      assert_error "A = A\nA", "can't infer type of constant A (maybe the constant refers to itself?)"
      assert_error "A = A.b\nA", "can't infer type of constant A (maybe the constant refers to itself?)"
    end

    it "rejects a pending reference and accepts a corrected value" do
      program = top_level_semantic("A = B\nB = A").program
      interpreter = Crystal::MathInterpreter.new(program)
      expression = parse("A + A")
      expect_raises(Crystal::TypeException, "can't infer type of constant A (maybe the constant refers to itself?)") do
        interpreter.interpret(expression)
      end
      program.types["B"].as(Crystal::Const).value = Crystal::NumberLiteral.new(4_u64)
      interpreter.interpret(expression).should eq(8_u64)
    end

    it "discards completed and pending values after an arithmetic error" do
      program = top_level_semantic("A = 8_u64\nZ = 0_u64\nB = A // Z").program
      interpreter = Crystal::MathInterpreter.new(program)
      expression = parse("B + B")
      2_u8.times do
        expect_raises(Crystal::TypeException, "Division by 0") do
          interpreter.interpret(expression)
        end
      end
      program.types["Z"].as(Crystal::Const).value = Crystal::NumberLiteral.new(2_u64)
      interpreter.interpret(expression).should eq(8_u64)
    end
  end
end
