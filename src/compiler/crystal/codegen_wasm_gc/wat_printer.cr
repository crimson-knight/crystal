# crystal: strict

module Crystal::WasmGC
  # Disassembles the exact module supplied to the host using Binaryen 126.
  # Reading the serialized output exposes encoding mistakes during debugging.
  module WatPrinter
    # Returns validated WAT or raises with Binaryen's diagnostic.
    def self.print(binary : Bytes) : String
      output = IO::Memory.new
      diagnostics = IO::Memory.new
      arguments = ["-", "-q", "--enable-gc", "--enable-reference-types", "--enable-bulk-memory",
                   "--enable-multivalue", "--enable-exception-handling", "-S", "-o", "-"]
      status = Process.run("wasm-opt", arguments, input: IO::Memory.new(binary), output: output, error: diagnostics)
      raise ArgumentError.new("Cannot print invalid WasmGC module: #{diagnostics}") unless status.success?
      output.to_s
    end
  end
end
