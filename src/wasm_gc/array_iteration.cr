# Ordinary mode preserves nonlocal break and next in the inline block.
module ArrayIteration(T)
  # Rechecks the size and buffer after each yield, including after growth.
  def each(& : T ->) : Nil
    index = 0_u32
    while index < wasm_size
      yield self[index]
      index += 1_u32
    end
  end
end
