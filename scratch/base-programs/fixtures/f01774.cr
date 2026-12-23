module Moo(T)
end

class Foo(T)
  include Moo(T)

  def foo(x : Moo(U)) forall U
    T
  end
end

Foo(Int32).new.foo(Foo(Char).new)
