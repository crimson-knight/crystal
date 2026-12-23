class Bar; end
class Baz < Bar; end

class Foo
  def initialize
    @x = Bar
  end

  def x
    @x
  end
end

Foo.new.x
