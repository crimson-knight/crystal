class Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Bar
end

foo = Foo.new(1)
bar = Bar.new

tuple = {foo, bar}
tuple_class = tuple.class
foo_class = tuple_class[0]
foo2 = foo_class.new(2)
foo2.x
