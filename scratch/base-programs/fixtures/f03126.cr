def foo
  yield
end

class Foo
  def initialize
    -> { self }
  end
end

foo do
  Foo.new
end
