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

# Keeps a failed compiler run distinct from a host failure or missing output.
class ManagedCompilationError < Exception
end

# Expects the compiler to reject *source_text* without writing a module.
# Raises `ManagedCompilationError` with its diagnostics.
def compile_refusal(source_text : String, *, emit : String? = nil) : Nil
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

# Writes *source_text* where the program of the block can require it by name.
def with_required_file(name : String, source_text : String, & : -> Nil) : Nil
  with_tempfile("#{name}.cr") do |path|
    File.write(path, source_text)
    yield
  end
end

# Expects a source error on *line* that says the target does not support *construct*.
def expect_refusal(line : UInt8, construct : String, source_text : String) : Nil
  error = expect_raises(ManagedCompilationError, /refusal\.cr:#{line}:/) { compile_refusal(source_text) }
  (error.message || "").should contain("wasm32-gc does not support #{construct}")
end

# Uses the driver and the host ABI so an invalid module or wrong bytes fail here.
# Set *native_difference* to the reason a managed-only program lacks a native oracle.
def run_managed_source(source_text : String, target : String = "wasm32-gc", *, exit_code : UInt8 = 0_u8, error_text : String = "", release : Bool = false, native_difference : String? = nil) : String
  raise ArgumentError.new("Give a reason for the native difference") if native_difference.try(&.blank?)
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
    stdout = output.to_s
    if ENV["CRYSTAL_SPEC_COMPARE_NATIVE"]? == "1" && !native_difference
      compare_native_source(input, status, stdout)
    end
    unless status.exit_code? == exit_code && errors.to_s == error_text
      raise "Node exited #{status}: #{errors}"
    end
    stdout
  end
end

private def compare_native_source(input : String, guest_status : Process::Status, guest_output : String) : Nil
  with_temp_executable("wasm-gc-native") do |executable|
    diagnostics = IO::Memory.new
    compilation = Process.run("bin/crystal", ["build", input, "-o", executable], error: diagnostics)
    raise "Native compilation failed: #{diagnostics}" unless compilation.success?

    output = IO::Memory.new
    status = Process.run(executable, [] of String, output: output)
    unless status.normal_exit? && status.exit_code? == guest_status.exit_code? && output.to_s == guest_output
      fail "Native (#{status}) stdout #{output.to_s.inspect}\nWasmGC (#{guest_status}) stdout #{guest_output.inspect}"
    end
  end
end
