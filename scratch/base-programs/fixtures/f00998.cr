class MyType
  class Bar
  end
end

class Foo(T)
  def bar
    T::Bar.new
  end
end

Foo(MyType).new.bar
