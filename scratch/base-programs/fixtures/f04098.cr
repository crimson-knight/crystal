require "prelude"

struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

FOO = Foo.new(1)

if 1 == 2
  foo = Foo.new(1)
else
  foo = FOO
end
foo.x
