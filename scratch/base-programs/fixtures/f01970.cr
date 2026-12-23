lib LibFoo
  fun foo(x : Void*) : Float64
end

class Foo
  def to_unsafe
    Pointer(Int32).malloc(1_u64)
  end
end

LibFoo.foo(Foo.new)
