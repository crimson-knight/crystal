class Foo
  def initialize(@x : Int32)
  end

  def foo
    a = 2
    ->{ self.x &+ a }
  end

  def x
    @x
  end
end

Foo.new(1).foo.call
