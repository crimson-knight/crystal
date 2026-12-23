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

abstract class Base
end

class Gen(T) < Base
  def self.x
    T.foo
  end
end

Gen(Foo).as(Base.class).x &+ Gen(Bar).as(Base.class).x
