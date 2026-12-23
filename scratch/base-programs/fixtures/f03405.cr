module Moo
end

abstract class Foo(T)
  include Moo

  def foo
    bar
  end
end

class Bar(T) < Foo(T)
  def bar
  end
end

Bar(Int32).new.as(Moo).foo
