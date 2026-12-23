class Foo(T)
  @@bar = 1

  def bar
    @@bar
  end
end

Foo(Int32).new.bar
