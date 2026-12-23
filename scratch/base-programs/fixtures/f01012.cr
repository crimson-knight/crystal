class Bar(T)
end

class Foo(T)
  @bar = Bar(T).new

  def bar
    @bar
  end
end

Foo(Int32).new.bar
