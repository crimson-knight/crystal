module Moo
end

class Bar
  def self.boo
    1
  end
end

class Baz
  def self.boo
    'a'
  end
end

class Foo(T)
  include Moo

  def foo
    T.boo
  end
end

p = Pointer(Moo).malloc(1_u64)
p.value = Foo(Bar).new
x = p.value.foo

p.value = Foo(Baz).new

x
