class Foo
  @[Deprecated("Do not use me")]
  def m
  end
end

Foo.new.m
