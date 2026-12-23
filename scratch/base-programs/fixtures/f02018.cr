private class Foo
  def initialize(@x : Int32)
  end

  def foo
    @x + 20
  end
end

Foo.new(10).foo
