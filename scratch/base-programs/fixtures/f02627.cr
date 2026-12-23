class Foo
  @[Deprecated("Do not use me")]
  def m
  end

  def b
    m
  end
end

Foo.new.b
Foo.new.b
