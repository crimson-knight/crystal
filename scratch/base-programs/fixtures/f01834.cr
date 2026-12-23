require "prelude"

class Foo
  def [](index)
  end

  def size
    3
  end
end

a, *b, c = Foo.new
