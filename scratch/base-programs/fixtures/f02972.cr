class Foo(T)
  def foo
    1
  end
end

class Bar < Foo(Int32)
  def foo
    2
  end
end

Bar.new.as(Foo(Int32)).foo
