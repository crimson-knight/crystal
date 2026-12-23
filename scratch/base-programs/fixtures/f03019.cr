module Foo
  def self.foo
    1
  end
end

alias Bar = Foo

{% Bar %} # forces immediate resolution of `Bar`

private module Foo
  def self.foo
    10
  end
end

module Baz
  def self.foo
    100
  end
end

def foo(x)
  x.foo
end

foo(Foo || Baz) &+ foo(Bar || Baz)
