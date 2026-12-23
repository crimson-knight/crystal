class Foo
  def initialize(@x : Int32)
  end
end

class Bar
  def initialize(@y : Int32, @x : Char)
  end
end

foo = Foo.new(1)
bar = Bar.new(2, 'a')
union = foo || bar
union.@x
