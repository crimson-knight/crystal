require "./spec_helper"

# Keeps a failed compiler run distinct from a host failure or missing output.
private class ManagedCompilationError < Exception
end

private def compile_refusal(source_text : String, *, emit : String? = nil) : Nil
  with_tempfile("refusal.cr", "refusal.wasm") do |input, output|
    File.write(input, source_text)
    diagnostics = IO::Memory.new
    flags = ["build", "--no-color", "--target", "wasm32-gc", "--prelude", "wasm_gc/prelude", input, "-o", output]
    flags << "--emit" << emit if emit
    status = Process.run("bin/crystal", flags, error: diagnostics)
    status.exit_code.should eq(1)
    File.exists?(output).should be_false
    raise ManagedCompilationError.new(diagnostics.to_s)
  end
end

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

      it "leaves a missing opening parenthesis to the parser" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal("pointerof")
        end
        (error.message || "").should contain("expecting token '('")
      end
    end
  end
end
