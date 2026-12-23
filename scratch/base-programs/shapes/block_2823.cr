macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

abstract class Base(T)
  def go
    {1, 2}.map { mark }
    1
  end
end

class Foo(U) < Base(U)
  def self.mark(name = 1)
    name
  end
end

p(Foo(Int32).new.go)
