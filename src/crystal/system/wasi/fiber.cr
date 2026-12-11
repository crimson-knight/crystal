module Crystal::System::Fiber
  # Each stack comes out of the module's linear memory, which ends at 4 GiB,
  # so a wasm32 program runs out of room for stacks after a few hundred live
  # fibers (WASM.md, Fibers). The error names that limit instead of handing
  # the scheduler a null stack.
  def self.allocate_stack(stack_size, protect) : Void*
    pointer = LibC.malloc(stack_size)
    if pointer.null?
      raise RuntimeError.new("Cannot allocate new fiber stack: each wasm32 fiber takes #{stack_size // (1024 * 1024)} MiB of linear memory, which ends at 4 GiB")
    end
    pointer
  end

  def self.reset_stack(stack : Void*, stack_size : Int, protect : Bool) : Nil
  end

  def self.free_stack(stack : Void*, stack_size) : Nil
    LibC.free(stack)
  end
end
