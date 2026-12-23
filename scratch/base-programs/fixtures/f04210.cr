class Foo
  def foo
    self.bar
  end

  def bar
    1
  end
end

class Bar < Foo
end

struct Nil
  def foo
    2
  end
end

f = Bar.new || nil
f.foo.to_i!
