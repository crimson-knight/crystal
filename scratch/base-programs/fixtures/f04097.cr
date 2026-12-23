require "prelude"

struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

FOO = Foo.new(1)

FOO.x
