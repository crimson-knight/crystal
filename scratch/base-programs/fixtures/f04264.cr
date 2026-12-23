class Foo
  def method
    1
  end
end

class Bar < Foo
  def method
    2
  end
end

def foo
  with (Bar.new || Foo.new) yield
end

foo { method }
