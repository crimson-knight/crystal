lib LibC
  fun foo(callback : ->)
end

class Foo
  def bar
  end
end

foo = Foo.new
LibC.foo(->foo.bar)
