struct StaticArray
  def size
    N
  end
end

x = uninitialized UInt8[sizeof(Float64)]
x.size
