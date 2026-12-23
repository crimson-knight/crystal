module Moo
end

module Moo2
  include Moo
end

abstract class Foo
  abstract def foo(x : Moo2)
end

class Bar < Foo
  def foo(x : Moo)
  end
end
