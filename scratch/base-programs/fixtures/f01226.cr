lib LibFoo
  struct Bar
    x : Int32
  end

  fun foo(x : Int32, y : Bar*) : Int32
end

class Foo
  def initialize
    LibFoo.foo(1, out @two)
  end

  def two
    @two
  end
end

Foo.new.two
