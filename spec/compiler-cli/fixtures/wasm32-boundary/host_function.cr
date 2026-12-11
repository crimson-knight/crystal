require "./wasm_boundary"

# A function the host supplies. browser/runner.mjs gives `probe_host.add`, as
# a web page gives a module its own functions; the wasmtime command line
# cannot supply one, so there the module does not instantiate at all.
@[Link(wasm_import_module: "probe_host")]
lib LibProbeHost
  fun add(left : Int32, right : Int32) : Int32
end

WasmBoundary.observe("import.host_function") do
  LibProbeHost.add(2, 3) == 5 ? {"works", "a `lib` fun the host supplies, through @[Link(wasm_import_module:)]"} : {"no", "wrong sum"}
end
