abstract struct Foo
end

struct Bar < Foo
  def initialize
    @x = 42
  end

  def x
    @x
  end
end

abstract struct Foo2
end

struct Bar2 < Foo2
  def initialize
    @x = 84
  end

  def x
    @x
  end
end

foo = Bar.new.as(Foo)
foo2 = Bar2.new.as(Foo2)

f = foo || foo2
f.x
