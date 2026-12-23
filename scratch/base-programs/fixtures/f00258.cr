require "prelude"

class Foo
  include Enumerable(Int32 | Float64)

  def each
    yield 1
    yield 1.5
  end
end

foo = Foo.new
foo.map &.to_f
