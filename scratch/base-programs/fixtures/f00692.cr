class Foo
  def foo
    1
  end
end

class Bar < Foo
end

class Baz
  def foo
    'a'
  end
end

a = Foo.new || Bar.new || Baz.new
a.foo
