module Moo
  def initialize
    @a = 1
  end

  def a
    @a
  end
end

class Foo
  include Moo

  def initialize
    @b = 2
    super
  end

  def b
    @b
  end
end

b = Foo.new
b.a + b.b
