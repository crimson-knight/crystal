macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

abstract class Base(T)
  def self.go
    1.times { mark(1) }
    1
  end
end

class Foo(U) < Base(U)
  def self.mark(name = 1)
    name
  end
end

p Foo(Int32).go
