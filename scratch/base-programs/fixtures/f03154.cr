fun __crystal_malloc_atomic64(size : UInt64) : Void*
  Pointer(Void).new(0_u64)
end

class Foo
  @x : Foo?

  def foo
    -> { @x }
  end
end

x = Foo.new
-> { x }

y = Pointer(Void).new(0_u64)
-> { y }

x.foo
nil
