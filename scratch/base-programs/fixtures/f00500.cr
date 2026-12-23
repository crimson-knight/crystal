class Foo
  def foo
    x = @x
    if x
      x.foo
    else
      1
    end
  end
end

class Bar < Foo
  def initialize(@x : Foo)
  end
end

Bar.new(Foo.new).foo
