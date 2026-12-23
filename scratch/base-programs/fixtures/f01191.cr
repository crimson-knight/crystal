class Foo
  def initialize
    @x = ->(x : Int32, y : Bool) : String { "" }
  end

  def x
    @x
  end
end

Foo.new.x
