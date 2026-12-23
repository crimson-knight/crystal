abstract class Foo(T)
end

class Bar(T) < Foo(T)
  def foo
    1
  end
end

ptr = Pointer(Foo(Int32)).malloc(1_u64)
ptr.value = Bar(Int32).new
ptr.value.foo
