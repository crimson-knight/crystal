require "./spec_helper"

describe "wasm32-gc driver" do
  before_each { require_wasm_gc_tools }

  describe ".build" do
    it "preserves the order of separate calls" do
      run_managed_source(%(puts "first"\nputs "second")).should eq("first\nsecond\n")
    end

    context "at the boundary" do
      it "emits an empty entry for an empty source" do
        run_managed_source("").should eq("")
      end
    end

    context "just past the boundary" do
      it "publishes nothing for an incomplete expression" do
        expect_raises(ManagedCompilationError, /^Error: unexpected token: EOF$/m) do
          compile_refusal("puts (")
        end
      end
    end
  end

  describe "#lower" do
    it "keeps embedded zero bytes" do
      run_managed_source(%(puts "A\\0B")).should eq("A\0B\n")
    end

    context "at the boundary" do
      it "preserves a standalone newline" do
        run_managed_source(%(puts "\\n")).should eq("\n")
      end
    end

    context "just past the boundary" do
      it "fails on an unresolved name before emitting a module" do
        expect_raises(ManagedCompilationError, /^Error: undefined local variable or method 'missing_text' for top-level$/m) do
          compile_refusal("puts missing_text")
        end
      end
    end
  end

  describe "#wasm_gc?" do
    it "accepts the explicit triple" do
      run_managed_source(%(puts "gc"), "wasm32-unknown-gc").should eq("gc\n")
    end

    context "at the boundary" do
      it "01 writes the literal through a managed byte array" do
        run_managed_source(%(puts "hello")).should eq("hello\n")
      end
    end

    context "just past the boundary" do
      it "keeps an unknown target on the normal target diagnostic path" do
        expect_raises(ManagedCompilationError, /^Error: Invalid target triple: wasm32-gcx$/m) do
          compile_refusal(%(puts "hello"), target: "wasm32-gcx")
        end
      end
    end
  end

  describe "#puts" do
    it "appends a newline to a nonempty line" do
      run_managed_source(%(puts "line")).should eq("line\n")
    end

    context "at the boundary" do
      it "keeps empty lines, multibyte text and an existing final newline" do
        run_managed_source(%(puts ""\nputs "é\\n")).should eq("\né\n")
      end

      it "handles the first two-byte signed length" do
        line = "x" * 63
        run_managed_source(%(puts "#{line}")).should eq("#{line}\n")
      end
    end

    context "just past the boundary" do
      it "rejects a missing argument in semantic analysis" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'puts' \(given 0, expected 1\)$/m) do
          compile_refusal("puts")
        end
      end

      it "rejects an extra argument in semantic analysis" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'puts' \(given 2, expected 1\)$/m) do
          compile_refusal(%(puts "a", "b"))
        end
      end
    end
  end
end
