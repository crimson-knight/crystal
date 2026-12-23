module Moo
  def moo
    2
  end
end

class Foo
  include Moo
end

class Bar
  include Moo
end

def foo(io)
  if io.is_a?(Moo)
    io.moo
  else
    3
  end
end

io = Foo.new.as(Moo) || 1
foo(io)
