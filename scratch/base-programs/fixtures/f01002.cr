abstract class Foo(T)
end

class Bar < Foo(Int32)
  def foo
    1
  end
end

ptr = Pointer(Foo(Int32)).malloc(1_u64)
ptr.value = Bar.new
ptr.value.foo
