require "prelude"

class Foo
  include Indexable(Int32)

  def unsafe_fetch(index)
    index &+ 1
  end

  def size
    3
  end
end

a, b, c = Foo.new
a &* 100 &+ b &* 10 &+ c
