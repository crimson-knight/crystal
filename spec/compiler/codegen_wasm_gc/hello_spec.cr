require "spec"
require "../../support/tempfile"

# Uses the driver and the host ABI so an invalid module or wrong bytes fail here.
private def run_managed_source(source_text : String, target : String = "wasm32-gc") : String
  with_tempfile("wasm-gc-hello.cr", "wasm-gc-hello.wasm") do |input, path|
    File.write(input, source_text)
    diagnostics = IO::Memory.new
    flags = ["build", "--target", target, "--prelude", "wasm_gc/prelude", input, "-o", path]
    compilation = Process.run("bin/crystal", flags, error: diagnostics)
    unless compilation.success?
      File.exists?(path).should be_false
      raise "Compilation failed: #{diagnostics}"
    end
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run("node", ["-e", <<-'JS', path], output: output, error: errors)
      const bytes = require('node:fs').readFileSync(process.argv[1])
      const moduleBytes = new WebAssembly.Module(bytes)
      const instance = new WebAssembly.Instance(moduleBytes, { crystal_host: {
        write(fd, value, offset, length) {
          const out = Buffer.alloc(length)
          for (let i = 0; i < length; i++) out[i] = instance.exports.bytes_get(value, offset + i)
          require('node:fs').writeSync(fd, out)
        },
        exit(code) { process.exit(code) }
      }})
      instance.exports._start()
      JS
    raise "Node failed: #{errors}" unless status.success?
    output.to_s
  end
end

describe "wasm32-gc driver" do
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
        expect_raises(Exception, /expecting|unterminated|unexpected/) do
          run_managed_source("puts (")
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
        expect_raises(Exception, /undefined local variable or method 'missing_text'/) do
          run_managed_source("puts missing_text")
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
        expect_raises(Exception, /Invalid target triple: wasm32-gcx/) do
          run_managed_source(%(puts "hello"), "wasm32-gcx")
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
        expect_raises(Exception, /wrong number of arguments/) do
          run_managed_source("puts")
        end
      end

      it "rejects an extra argument in semantic analysis" do
        expect_raises(Exception, /wrong number of arguments/) do
          run_managed_source(%(puts "a", "b"))
        end
      end
    end
  end
end
