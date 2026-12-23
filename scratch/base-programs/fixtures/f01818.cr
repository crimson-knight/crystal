module Moo
end

class Foo
end

class Bar < Foo
  include Moo
end

class Gen(T)
  def self.foo(x : T)
  end
end

Gen(Foo.class).foo(Moo)
