class Wrapped
  def foo(x, y, z)
    x &+ y &+ z
  end
end

class Foo
  def initialize(@wrapped : Wrapped)
  end

  macro method_missing(call)
    @wrapped.{{call}}
  end
end

Foo.new(Wrapped.new).foo(1, 2, 3)
