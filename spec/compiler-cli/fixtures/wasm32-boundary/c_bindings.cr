require "./wasm_boundary"

# A function of wasi-libc, which every wasm32 build links.
lib LibC
  fun strlen(s : UInt8*) : SizeT
end

WasmBoundary.observe("c_bindings.libc") do
  LibC.strlen("seven!!") == 7 ? {"works", "a `lib` fun from wasi-libc"} : {"no", "strlen gave a wrong length"}
end
