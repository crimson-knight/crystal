class Foo
  @x : *{Int32, Char} -> String

  def initialize
    @x = ->(x : Int32, y : Char) { "a" }
  end

  def x
    @x
  end
end

Foo.new.x
