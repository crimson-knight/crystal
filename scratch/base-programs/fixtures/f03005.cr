struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Bar
  def initialize(@y : Int32, @x : Char)
  end

  def x
    @x
  end
end

foo = Foo.new(10)
bar = Bar.new(2, 'a')
union = bar || foo
var = union.@x
if var.is_a?(Char)
  var
else
  'b'
end
