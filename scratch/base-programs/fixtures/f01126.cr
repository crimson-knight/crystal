lib LibC
  fun foo(x : Int32*)
end

class Foo
  def initialize
    LibC.foo(out @x)
    @x + 2
  end

  def x
    @x
  end
end

foo = Foo.new
foo.x
