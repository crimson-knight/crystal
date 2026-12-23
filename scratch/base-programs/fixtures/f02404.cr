struct StaticArray(T, N)
  def size
    N
  end
end

SIZE = 1 * 2
x = uninitialized UInt8[SIZE]
x.size
a = 1
