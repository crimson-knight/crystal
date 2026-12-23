class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

def foo(a : Foo)
  a.foo
end

bar = ->foo(Foo)
bar.call(Bar.new)
