module Foo
  abstract def foo(x : Int32, y : Array(Int32))
end

class Bar
  include Foo

  def foo(x : Quux, y : Array(Quux)) forall Quux
    x
  end
end

class Quux
end
