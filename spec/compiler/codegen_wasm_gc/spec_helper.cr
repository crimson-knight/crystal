require "spec"
require "../../support/tempfile"

private module WasmGCSpecHelpers
  enum ToolAction : UInt8
    Run
    Pending
    Fail
  end

  private def wasm_gc_tool_action(found : Bool, required : String?) : ToolAction
    return ToolAction::Run if found
    required == "1" ? ToolAction::Fail : ToolAction::Pending
  end

  # Check before entering the example so expect_raises(Exception) cannot
  # catch the spec runner's pending or failure exception.
  private def require_wasm_gc_tools(*, node : Bool = true) : Nil
    required = ENV["CRYSTAL_SPEC_REQUIRE_WASM_GC"]?
    list_of_tools = node ? {"wasm-opt", "node"} : {"wasm-opt"}
    list_of_tools.each do |tool|
      action = wasm_gc_tool_action(!!Process.find_executable(tool), required)
      next if action.run?

      message = "Missing #{tool} on PATH. Run scripts/wasm32-tools.sh --gc-spec"
      fail(message) if action.fail?
      # Spec's pending summary prints only the example description.
      STDERR.puts message
      pending!(message)
    end
  end

  # Mixed groups also contain examples that can run without these tools.
  private def it_with_wasm_gc(description : String, *, node : Bool, file : String = __FILE__, line : Int32 = __LINE__, end_line : Int32 = __END_LINE__, &block : ->) : Nil
    it(description, file, line, end_line) do
      require_wasm_gc_tools(node: node)
      block.call
    end
  end
end

include WasmGCSpecHelpers

# Uses the driver and the host ABI so an invalid module or wrong bytes fail here.
# Compares the guest's termination status and stderr before returning stdout.
def run_managed_source(source_text : String, target : String = "wasm32-gc", *, exit_code : UInt8 = 0_u8, error_text : String = "", release : Bool = false) : String
  with_tempfile("wasm-gc-example.cr", "wasm-gc-example.wasm") do |input, path|
    File.write(input, source_text)
    diagnostics = IO::Memory.new
    flags = ["build", "--target", target, "--prelude", "wasm_gc/prelude", input, "-o", path]
    flags << "--release" if release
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
    unless status.exit_code == exit_code && errors.to_s == error_text
      raise "Node exited #{status.exit_code}: #{errors}"
    end
    output.to_s
  end
end
