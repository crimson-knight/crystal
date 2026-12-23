class Foo(T)
  @[Deprecated("Do not use me")]
  def self.m
  end
end

Foo(Int32).m
