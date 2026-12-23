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

module Gen(T)
  def self.x
    T.foo
  end
end

(Gen(Foo) || Gen(Bar)).x &+ (Gen(Bar) || Gen(Foo)).x
