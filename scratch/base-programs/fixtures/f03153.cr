fun __crystal_malloc64(size : UInt64) : Void*
  Pointer(Void).new(0_u64)
end

struct Foo
  @a = 1.2
  @b = true
end

x = 0
y = Foo.new
-> { {x, y} }
nil
