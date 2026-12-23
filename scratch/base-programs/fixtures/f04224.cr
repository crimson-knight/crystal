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

def foo
  return Foo.new if 1 == 1
  Bar.new
end

foo.foo
