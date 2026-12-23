class Foo
  def foo(x, z = 2)
    x &+ z &+ 1
  end
end

class Bar
  def foo(x, z = 2)
    x &+ z
  end
end

a = Foo.new || Bar.new
a.foo 1, z: 20
