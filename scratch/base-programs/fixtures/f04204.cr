class Foo
  def foo
    @x = 1
  end
end

class Bar < Foo
end

f = Foo.new || Bar.new
f.foo
