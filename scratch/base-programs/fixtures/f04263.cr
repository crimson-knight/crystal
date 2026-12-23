class Foo
  def method(x : Int32)
    10
  end

  def method(x : Float64)
    20
  end
end

def foo
  with Foo.new yield
end

foo do
  method(1 || 1.5)
end
