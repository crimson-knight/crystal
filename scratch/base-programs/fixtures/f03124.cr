def bar
  yield
end

class Foo
  def initialize(@x : Int32)
  end

  def foo
    bar do
      a = 2
      ->{ @x &+ a }
    end
  end
end

Foo.new(1).foo.call
