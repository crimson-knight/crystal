struct StaticArray
  def size
    N
  end
end

x = uninitialized UInt8[sizeof(Int32)]
x.size
