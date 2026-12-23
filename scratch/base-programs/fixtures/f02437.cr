class Foo
  def initialize
    @x = 1
  end
end
class Bar < Foo
  def initialize
    super
  end
end
class Baz < Bar
end
Baz.new
