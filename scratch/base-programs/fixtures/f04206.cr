class Object
  def bar
    1
  end
end

class Foo
  def foo
    bar
  end
end

class Bar < Foo
end

f = Foo.new || Bar.new
f.foo
