class Gen(T)
  def foo : Gen(T)
    self
  end
end

class Foo
  def initialize
    @x = Gen(Int32).new.foo
  end
end

Foo.new.@x
