module Foo
  def initialize(@x = "foo")
  end
end

class Bar(T)
  include Foo

  @y = 42
end

class Baz < Bar(String); end

Baz.new
