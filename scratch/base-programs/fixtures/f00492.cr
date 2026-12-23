class Foo
  def initialize(@x : Int32)
  end
end

class Bar < Foo
end

foo = Foo.new(1) || Bar.new(2)
foo.@x
