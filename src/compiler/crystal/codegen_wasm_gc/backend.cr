# crystal: strict
require "./module_builder"
require "./refusals"
require "./instructions"
require "./frame"
require "./type_planner"
require "./lowering"
require "./delayed_read"
require "./delayed_use"
require "./deferred_values"
require "./numeric"
require "./managed_values"
require "./wat_printer"

# Publishes a module only after validating each encoding of the typed program.
class Crystal::WasmGC::Backend
  private FEATURES = ["--enable-gc", "--enable-reference-types", "--enable-multivalue",
                      "--enable-bulk-memory", "--enable-exception-handling", "-q"]

  # Runs the managed backend on the cleaned AST. Release mode runs Binaryen
  # only after the original module has passed validation.
  def self.build(program : Program, node : ASTNode, output_filename : String) : Nil
    binary = Lowering.new(program).lower(node)
    validate(binary)
    if program.has_flag?("release")
      # Binaryen 126 converts if/throw into br_if with an eagerly evaluated
      # exception object. Keep those allocations on the cold path.
      binary = transform(binary, ["--closed-world", "-O3", "--skip-pass=remove-unused-brs", "-o", "-"])
      validate(binary)
    end
    File.write(output_filename, binary)
  end

  private def self.validate(binary : Bytes) : Nil
    transform(binary, ["-o", "/dev/null"])
  end

  private def self.transform(binary : Bytes, options : Array(String)) : Bytes
    errors = IO::Memory.new
    output = IO::Memory.new
    status = Process.run("wasm-opt", ["-"] + FEATURES + options, input: IO::Memory.new(binary), output: output, error: errors)
    raise CompilerError.new("wasm32-gc validation failed: #{errors}") unless status.success?
    output.to_slice
  rescue ex : File::NotFoundError
    raise CompilerError.new("wasm32-gc requires wasm-opt on PATH (scripts/wasm32-tools.sh --gc)")
  end
end
