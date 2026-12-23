class Foo
  def initialize
    @a = 1
  end

  def initialize
    @a = 1
    @b = 2
  end

  def a
    @a
  end

  def b
    @b
  end
end

a = Foo.new
a.a + a.b
