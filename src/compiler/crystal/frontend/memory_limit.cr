module Crystal
  # Holds the frontend to a fixed memory budget: the GC heap may not grow past
  # *bytes*, and an allocation the budget cannot satisfy ends the process with
  # a clear message (exit status 3) instead of a crash or an endless series of
  # collections. In a browser the budget sits below the WebAssembly memory
  # maximum, leaving room for the stacks and the C allocator.
  module FrontendMemoryLimit
    EXIT_STATUS = 3

    # Smallest accepted `memory_limit_bytes` value (`0` disables and resets any
    # previously installed heap limit; `1..MAX_BYTES` installs a cap).
    MIN_BYTES = 0_i64

    # Largest accepted `memory_limit_bytes` value (`4_294_967_295` bytes, matching
    # the 32-bit `LibGC::Word` ceiling on `wasm32-wasi`).
    MAX_BYTES = UInt32::MAX.to_i64

    lib LibGCLimit
      fun set_oom_fn = GC_set_oom_fn(handler : LibC::SizeT -> Void*)
    end

    # Returns an error message when *bytes* lies outside `MIN_BYTES..MAX_BYTES`,
    # or `nil` when valid.
    def self.validation_error(bytes : Int64) : String?
      if bytes < MIN_BYTES || bytes > MAX_BYTES
        "memory_limit_bytes must be between #{MIN_BYTES} and #{MAX_BYTES}, got #{bytes}"
      end
    end

    # Applies *bytes* (`1..MAX_BYTES`) as the Boehm GC maximum heap size, or
    # resets the limit to unlimited when *bytes* is `0`.
    def self.apply(bytes : Int64) : Nil
      if error = validation_error(bytes)
        raise ArgumentError.new(error)
      end

      if bytes == 0
        reset
        return
      end

      LibGC.set_max_heap_size(LibGC::Word.new(bytes))
      LibGCLimit.set_oom_fn(->(size : LibC::SizeT) do
        # Allocating here would fail too: write with no allocation.
        message = "Error: out of memory: the type check needs more than the memory limit (--memory-limit)\n"
        LibC.write(2, message.to_unsafe, message.bytesize)
        LibC.exit(EXIT_STATUS)
        Pointer(Void).null
      end)
    end

    # Clears any previously installed Boehm GC maximum heap size (`0` means
    # unlimited in `GC_set_max_heap_size`).
    def self.reset : Nil
      LibGC.set_max_heap_size(LibGC::Word.new(0))
    end
  end
end
