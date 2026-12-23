abstract class Foo(E)
  abstract def foo
end

abstract class Bar(E) < Foo(E)
end

class Baz(E) < Bar(E)
  def foo
  end
end

ptr = Pointer(Foo(String)).malloc(1_u64)

Baz(String).new

x = ptr.value
if x.is_a?(Bar)
  x.foo
end
