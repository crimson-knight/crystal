module Moo
end

module Moo2
  include Moo
end

class Child
  include Moo2
end

abstract class Foo
  abstract def foo(x : Child)
end

class Bar < Foo
  def foo(x : Moo)
  end
end
