class Foo(T)
  @x : T = bar

  def bar
    1
  end
end

Foo(Int32).new
