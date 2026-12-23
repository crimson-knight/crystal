class Foo
  def foo(z)
    z
  end
end

class Bar < Foo
  def foo(z)
    x = ->{ super }
    x.call
  end
end

Bar.new.foo(1)
