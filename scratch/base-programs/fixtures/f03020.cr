class Foo
  def foo
    1
  end
end

class Bar1 < Foo
  def foo
    10
  end
end

alias Fred = Foo
{% Fred %} # forces immediate resolution of `Foo`

private class Foo
  def foo
    100
  end
end

private class Bar2 < Foo
  def foo
    1000
  end
end

Fred.new.as(Fred).foo &+ Foo.new.as(Foo).foo
