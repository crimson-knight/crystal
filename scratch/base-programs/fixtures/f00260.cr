class Foo
  def initialize(x = nil)
    yield
  end
end

Foo.new {}
