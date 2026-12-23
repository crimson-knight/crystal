class Foo
  def initialize(@x = "foo")
  end
end

class Bar(T) < Foo
  @y = 42
end

class Baz < Bar(String); end

Baz.new
