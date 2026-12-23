lib LibFoo
  fun foo(x : Int32, y : Float64*) : Int32
end

class Foo
  def initialize
    @err = LibFoo.foo(1, out @two)
  end

  def err
    @err
  end
end

Foo.new.err
