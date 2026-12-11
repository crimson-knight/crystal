# The shared helper of the wasm32 boundary probes (see WASM.md). A probe
# program calls `WasmBoundary.observe` once per row of WASM.md it proves; each
# call prints one line, `obs <id> <verdict> <detail>`, where the verdict is
# `works`, `partly` or `no`, the words WASM.md's host columns use.
# spec/compiler-cli/wasm32-boundary_spec.cr compares those lines with WASM.md.
module WasmBoundary
  # Prints the observation the block returns, a verdict and a detail. An
  # exception that escapes the block is observed as `no`, with its class and
  # message as the detail.
  def self.observe(id : String, & : -> {String, String}) : Nil
    verdict, detail = begin
      yield
    rescue exception
      {"no", "#{exception.class}: #{exception.message}"}
    end
    STDOUT.puts "obs #{id} #{verdict} #{detail.gsub('\n', ' ')}"
    STDOUT.flush
  end

  # The host the probe runs in, as the boundary spec names it in the
  # `WASM_HOST` environment variable: `wasmtime` or `browser`.
  def self.host : String
    ENV["WASM_HOST"]? || "wasmtime"
  end

  # The directory the host lends the probe for files (a WASI preopen).
  def self.sandbox : String
    ENV["WASM_SANDBOX"]? || "/sandbox"
  end
end
