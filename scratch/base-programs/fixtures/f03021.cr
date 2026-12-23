class Foo
  def self.foo
    1
  end
end

class Bar1 < Foo
  def self.foo
    10
  end
end

alias Fred = Foo
{% Fred %} # forces immediate resolution of `Foo`

private class Foo
  def self.foo
    100
  end
end

private class Bar2 < Foo
  def self.foo
    1000
  end
end

Fred.as(Fred.class).foo &+ Foo.as(Foo.class).foo
