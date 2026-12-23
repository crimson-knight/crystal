class Foo
  def foo(x : Int32)
    x
  end

  def foo(x : Float64)
    x
  end
end

class Bar < Foo
  def foo(obj)
    super(obj)
  end
end

z = Bar.new.foo(3 || 2.5)
z.to_i!
