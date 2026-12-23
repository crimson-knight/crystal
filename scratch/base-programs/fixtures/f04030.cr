class Foo
  def initialize(@x : Int32, @y : Int32, @z : Int32)
  end
end

Foo.new(1, 2, 3)

instance_sizeof(Foo)
