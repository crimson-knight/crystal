class Foo(T)
  @[Deprecated("Do not use me")]
  def m
  end
end

Foo(Int32).new.m
