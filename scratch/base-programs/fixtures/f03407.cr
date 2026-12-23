class Foo
end

class Baz(T) < Foo
  def baz
  end
end

def x(z)
end

f = uninitialized Foo
if f.is_a?(Baz)
  x(f.baz)
end

Baz(Int32).new
