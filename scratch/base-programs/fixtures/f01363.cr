class Foo
  @x : NamedTuple(x: Int32, y: Char)

  def initialize
    a = {x: 1, y: 'a'}
    @x = a
  end

  def x
    @x
  end
end

Foo.new.x
