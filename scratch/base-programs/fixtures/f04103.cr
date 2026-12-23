struct Foo
  def bar
    2
  end
end

def foo(x)
  x = x.bar
end

foo(Foo.new)
