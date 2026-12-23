class Foo
  def initialize(@x : Int8, @y : Int32, @z : Int16)
  end
end

Foo.new(1, 2, 3)

instance_alignof(Foo)
