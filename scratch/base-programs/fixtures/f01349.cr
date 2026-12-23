struct Int32
  def foo : Int32?
    1
  end
end

class Foo
  def initialize
    @x = 1.foo || 2
  end
end

Foo.new.@x
