class Foo
  def foo
    bar
  end

  def bar
    @a = 1
  end
end

f = Foo.new
f.foo
