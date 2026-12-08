module Crystal::Beryl::TLS
  # :nodoc:
  #
  # Gives back to the kernel the stack pages a fiber touched below its
  # current frame. A TLS handshake reaches deep into the stack (key
  # exchange, signature, key schedule) and Crystal keeps a finished
  # fiber's stack, touched pages and all, in a pool for the next fiber
  # it starts, which is often the next connection's. Released here, those
  # pages stop counting against every idle connection; the next deep call
  # on that stack faults them in again, zeroed.
  #
  # Linux only, where `MADV_DONTNEED` frees the pages at once; elsewhere it
  # does nothing.
  module FiberStackPages
    # The guard page Crystal keeps at the low end of a fiber stack.
    GUARD_BYTESIZE = 4_096
    # Pages kept below the frame of this method, for the calls that follow.
    KEPT_BELOW_FRAME_PAGE_COUNT = 2

    # The system's page size.
    def self.page_bytesize : UInt64
      {% if flag?(:unix) %}
        LibC.sysconf(LibC::SC_PAGESIZE).to_u64
      {% else %}
        4_096_u64
      {% end %}
    end

    # Releases the current fiber's stack pages below this method's frame,
    # keeping `KEPT_BELOW_FRAME_PAGE_COUNT` pages of room. Returns the bytes
    # released (0 where nothing is done). Never inlined, so the frame it
    # measures from is its own, below every frame of its caller.
    @[NoInline]
    def self.release_below_current_frame : Int64
      {% if flag?(:linux) && Fiber.has_constant?(:Stack) %}
        stack = Fiber.current.@stack
        lowest = stack.pointer.address
        highest = stack.bottom.address
        return 0_i64 if lowest == 0
        frame_marker = 0
        frame = pointerof(frame_marker).address
        # Only a fiber's own stack: the frame must lie inside it.
        return 0_i64 unless lowest < frame && frame < highest
        page = page_bytesize
        start = (lowest + GUARD_BYTESIZE + page - 1) & ~(page - 1)
        kept = KEPT_BELOW_FRAME_PAGE_COUNT * page
        return 0_i64 unless frame > kept
        finish = (frame - kept) & ~(page - 1)
        return 0_i64 unless start < finish
        bytesize = finish - start
        return 0_i64 unless LibC.madvise(Pointer(Void).new(start), bytesize, LibC::MADV_DONTNEED) == 0
        bytesize.to_i64
      {% else %}
        0_i64
      {% end %}
    end
  end
end
