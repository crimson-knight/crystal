lib LibC
  fun exit(x : Int32) : NoReturn
end

def bar(x)
end

module Moo
  def foo
    bar(moo)
  end
end

class Moo1
  include Moo

  def moo
    0
  end
end

class Moo2
  include Moo

  def moo
    LibC.exit(1)
  end
end

class Foo
  macro inherited
    io = uninitialized Moo
    io.foo
  end
end

class Bar < Foo
end
