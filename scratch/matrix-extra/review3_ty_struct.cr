lib C
  struct S
    a : Int32[4]
    b : StaticArray(UInt8, 8)
    c : Int32*
    d : Int32 -> Int32
  end
end
p sizeof(C::S)
