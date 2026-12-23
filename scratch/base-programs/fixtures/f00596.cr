lib LibC
  fun foo(callback : ->)
end

class Foo
  def foo
    LibC.foo(->{ bar })
  end

  def bar
  end
end

Foo.new.foo
