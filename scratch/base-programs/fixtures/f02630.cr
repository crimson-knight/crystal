class Foo(T)
  @[Deprecated("Do not use me")]
  def m
  end

  def b
    m
  end
end

Foo(Int32).new.b
Foo(Int64).new.b
