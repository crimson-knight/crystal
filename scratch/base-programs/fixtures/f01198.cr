lib LibFoo
  struct Bar
    x : Int32
  end

  $foo : Bar
end

class Foo
  def initialize
    @x = LibFoo.foo
  end

  def x
    @x
  end
end

Foo.new.x
