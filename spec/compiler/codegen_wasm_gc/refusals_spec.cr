require "./spec_helper"

describe "wasm32-gc refusals" do
  describe "--emit" do
    it "rejects each emit kind before writing a module" do
      {"llvm-ir", "llvm-bc", "asm", "obj", "asm,obj"}.each do |kind|
        expect_raises(ManagedCompilationError, /wasm32-gc does not support --emit/) do
          compile_refusal(%(puts "ok"), emit: kind)
        end
      end
    end

    it_with_wasm_gc "builds a runnable module without --emit", node: true do
      run_managed_source(%(puts "ok")).should eq("ok\n")
    end
  end

  describe ".check" do
    it_with_wasm_gc "preserves source text that names unsupported constructs", node: true do
      line = "pointerof Pointer(String) Fiber.yield spawn LibC.puts"
      run_managed_source(%(puts "#{line}")).should eq("#{line}\n")
    end

    context "at the boundary" do
      it_with_wasm_gc "permits a pointer to a scalar in an unused declaration", node: true do
        source = "def read_byte(value : Pointer(UInt8)) : Nil\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end

      it_with_wasm_gc "permits an unused library declaration", node: true do
        source = "lib Native\n  fun ping : Int32\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end
    end

    context "just past the boundary" do
      it "identifies the managed pointee at its constructor" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("puts \"before\"\nPointer(String).null")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(String) to a managed object")
      end

      it "locates pointerof at the start of the address expression" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("value = 42\npointerof(value)")
        end
        (error.message || "").should contain("wasm32-gc does not support pointerof")
      end

      it "locates the lib call at the method token" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:4:8/) do
          compile_refusal("lib Native\n  fun ping : Int32\nend\nNative.ping")
        end
        (error.message || "").should contain("wasm32-gc does not support lib calls (Native.ping)")
      end

      it "reports a fiber entry point even with the minimal prelude" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:7/) do
          compile_refusal("puts \"before\"\nFiber.yield")
        end
        (error.message || "").should contain("wasm32-gc does not support fibers (Fiber.yield)")
      end
    end
  end

  describe "#visit" do
    it "locates the read of a nonliteral constant" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("VALUE = 1 + 2\nputs VALUE")
      end
      (error.message || "").should contain("wasm32-gc does not support nonliteral constants")
    end

    it "locates executable code inside a type declaration" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("class Example\n  puts 1\nend")
      end
      (error.message || "").should contain("wasm32-gc does not support executable type bodies")
    end

    it "rejects an unsupported conversion at the call" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
        compile_refusal("puts 1.5.to_i32")
      end
      (error.message || "").should contain("wasm32-gc does not support conversion from Float64 to Int32")
    end

    it "locates a field initializer moved out of the class body by cleanup" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("class Example\n  @count = 23\n  def count : Int32\n    @count\n  end\nend\nputs Example.new.count")
      end
      (error.message || "").should contain("wasm32-gc does not support field initializers in type bodies")
    end

    it_with_wasm_gc "leaves ordinary calls intact", node: true do
      run_managed_source(%(puts "ready")).should eq("ready\n")
    end

    context "at the boundary" do
      it_with_wasm_gc "runs the program's own spawn method and Fiber struct", node: true do
        source = <<-'CRYSTAL'
          struct Fiber
            def self.label(count : Int32) : Int32
              count + 1
            end
          end
          class Nest
            def spawn(count : Int32) : Nil
              puts count
            end
            def fill : Nil
              spawn(3)
            end
          end
          puts Fiber.label(1)
          Nest.new.fill
          CRYSTAL
        run_managed_source(source, native_difference: "The native standard library declares Fiber as a class").should eq("2\n3\n")
      end

      it_with_wasm_gc "runs a top-level spawn method like a native build", node: true do
        source = "def spawn(count : Int32, step : Int32) : Nil\n  puts count + step\nend\nspawn(2, 3)"
        run_managed_source(source).should eq("5\n")
      end

      it_with_wasm_gc "gives the native size of a scalar", node: true do
        source = "puts sizeof(Bool)\nputs sizeof(Char)\nputs sizeof(Int64)\nputs alignof(UInt16)"
        run_managed_source(source).should eq("1\n4\n8\n2\n")
      end

      it_with_wasm_gc "distinguishes a method named spawn from bare spawn", node: true do
        source = "class Factory\n  def spawn : Nil\n  end\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end
    end

    context "just past the boundary" do
      it "detects a spawn block" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1/) do
          compile_refusal(%(spawn { puts "later" }))
        end
        (error.message || "").should contain("wasm32-gc does not support fibers (spawn)")
      end

      it "refuses calls that the native library's macros take from a method of the program" do
        {"spawn" => "fibers (spawn)", "record" => "the record macro", "p!" => "the p! macro"}.each do |identifier, construct|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:4:1/) do
            compile_refusal("def #{identifier}(count : Int32) : Nil\n  puts count\nend\n#{identifier}(2)")
          end
          (error.message || "").should contain("wasm32-gc does not support #{construct}")
        end
      end

      it "recognizes a managed class declared after its use" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1/) do
          compile_refusal("Pointer(View).null\nclass View\nend")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(View) to a managed object")
      end

      it "reports the original alias at the pointer site" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("alias Label = String\nPointer(Label).null")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(Label) to a managed object")
      end

      it "refuses the size of an object, which differs from a 64-bit native build" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:6/) do
          compile_refusal("puts sizeof(Int64)\nputs sizeof(String)")
        end
        (error.message || "").should contain("wasm32-gc does not support the memory layout of String")
      end

      it "leaves a missing opening parenthesis to the parser" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal("pointerof")
        end
        (error.message || "").should contain("expecting token '('")
      end
    end
  end
end
