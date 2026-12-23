require "prelude"

abstract struct Foo
end

struct Bar < Foo
  def foo
    1
  end
end

struct Baz < Foo
  def foo
    2
  end
end

x = Bar.new || Baz.new
x.as(Bar).foo
