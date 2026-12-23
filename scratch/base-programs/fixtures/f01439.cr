module Moo(T)
  @x : T = bar

  def bar
    1
  end
end

class Foo
  include Moo(Int32)
end

Foo.new
