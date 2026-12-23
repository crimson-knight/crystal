struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

f = ->(foo : Foo) { foo.x }

obj = Foo.new(2)
f.call(obj)
