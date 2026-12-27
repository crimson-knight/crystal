# crystal: strict

require "../gc_tuning"

module Crystal
  # Holds the frontend to a fixed memory budget: the GC heap may not grow past
  # *bytes*, and an allocation the budget cannot satisfy ends the process with
  # a clear message (exit status 3) instead of a crash or an endless series of
  # collections. In a browser the budget sits below the WebAssembly memory
  # maximum, leaving room for the stacks and the C allocator.
  module FrontendMemoryLimit
    EXIT_STATUS =  3_u8
    MIN_BYTES   = 0_u32
    MAX_BYTES   = UInt32::MAX

    lib LibGCLimit
      alias Handler = LibC::SizeT -> Void*
      fun get_oom_fn = GC_get_oom_fn : Handler
      fun set_oom_fn = GC_set_oom_fn(handler : Handler)
    end

    # The callback belongs to the embedding process. Remember it once
    # through replacements, then give it back at the end of the check.
    private CALLBACK_LOCK = Mutex.new
    @@previous_handler : LibGCLimit::Handler?

    # Parses a positive native heap size, retaining the host's full word
    # range. For a browser check, use `.request_bytes`.
    # Raises `Crystal::Error` naming the flag and the value when *text* is not
    # a whole number of bytes from 1 to `LibC::SizeT::MAX`: on wasm32 the
    # collector holds sizes below 4 GiB, and a larger limit would overflow
    # when it is applied instead of being refused here.
    def self.bytes(text : String) : UInt64
      limit_bytes = text.to_u64?
      unless limit_bytes && 0 < limit_bytes <= LibC::SizeT::MAX
        raise Error.new("Invalid --memory-limit: #{text.inspect} (a whole number of bytes from 1 to #{LibC::SizeT::MAX})")
      end
      limit_bytes
    end

    # Parses a browser heap cap. Zero releases a previous cap.
    def self.request_bytes(text : String) : UInt32
      bytes = text.to_u32?
      raise Error.new(range_error(text)) unless bytes
      bytes
    end

    # Validates the signed wire field before conversion to a wasm32 word.
    # Values on either side of the accepted range need precise diagnostics.
    def self.validation_error(bytes : Int64) : String?
      range_error(bytes.to_s) if bytes < 0 || bytes > MAX_BYTES
    end

    private def self.range_error(value : String) : String
      "memory_limit_bytes must be between #{MIN_BYTES} and #{MAX_BYTES}, got #{value}"
    end

    # Applies a signed request value after checking the browser bounds.
    def self.apply(bytes : Int64) : Nil
      if message = validation_error(bytes)
        raise ArgumentError.new(message)
      end
      apply(bytes.to_u64)
    end

    # The collector applies its growth limit only when it requests another
    # block. An already allocated heap must also fit a positive budget.
    # Use the same complete heap measurement as the collector-off ceiling.
    def self.heap_exceeds_limit?(bytes : UInt64) : Bool
      !bytes.zero? && GCTuning.full_heap_bytes > bytes
    end

    # Installs a native cap or releases the current frontend cap at zero.
    def self.apply(bytes : UInt64) : Nil
      return reset if bytes.zero?
      word = LibGC::Word.new(bytes)
      exit_on_limit(word) if heap_exceeds_limit?(bytes)
      CALLBACK_LOCK.synchronize do
        @@previous_handler ||= LibGCLimit.get_oom_fn
        LibGCLimit.set_oom_fn(->exit_on_limit(LibC::SizeT))
        LibGC.set_max_heap_size(word)
      end
    end

    # Restores the host callback and removes a limit owned by the frontend.
    # A second reset leaves the host's current settings untouched.
    # The cap belongs to the process. Run one capped check at a time
    # and finish its reset before the next check starts.
    def self.reset : Nil
      CALLBACK_LOCK.synchronize do
        if previous = @@previous_handler
          LibGC.set_max_heap_size(LibGC::Word.new(0))
          LibGCLimit.set_oom_fn(previous)
          @@previous_handler = nil
        end
      end
    end

    private def self.exit_on_limit(size : LibC::SizeT) : Void*
      # The allocation failure handler must be allocation-free.
      message = "Error: out of memory: the type check needs more than the memory limit (--memory-limit)\n"
      LibC.write(2, message.to_unsafe, message.bytesize)
      LibC.exit(EXIT_STATUS.to_i)
      Pointer(Void).null
    end
  end
end
