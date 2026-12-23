class Foo
  def initialize(@x = self, @y = 'a')
  end

  def y
    @y
  end
end

Foo.new(y: 'b').y
