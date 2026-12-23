struct StaticArray
  def size
    N
  end
end

class Foo
  def initialize
    @x = 1
    @y = 1
  end
end

x = uninitialized UInt8[instance_sizeof(Foo)]
x.size
