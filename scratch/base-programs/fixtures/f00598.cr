lib LibC
  fun foo(callback : ->)
end

class Foo
  def initialize
    @a = 1
  end

  def foo
    LibC.foo(->{ @a })
  end
end

Foo.new.foo
