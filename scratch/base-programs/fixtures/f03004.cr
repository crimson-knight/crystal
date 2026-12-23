struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Bar
  def initialize(@y : Int32, @x : Bool)
  end

  def x
    @x
  end
end

foo = Foo.new(10)
bar = Bar.new(2, true)
union = foo || bar
var = union.@x
if var.is_a?(Int32)
  var
else
  20
end
