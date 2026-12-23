require "prelude"

struct Foo
  X = Foo.new(1)
  Y = X

  def initialize(@value : Int32)
  end

  def value
    @value
  end
end

Foo::Y.value
