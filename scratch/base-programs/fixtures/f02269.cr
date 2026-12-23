lib LibC
  fun exit : NoReturn
end

module Moo
  def bar : Int32
    foo
    1
  end
end

class Foo
  include Moo

  def foo
    # Not implemented
    LibC.exit
  end
end

foo = Foo.new
foo.bar
