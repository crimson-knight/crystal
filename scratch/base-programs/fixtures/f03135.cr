struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

a = 1
f = ->(foo : Foo) {
  foo.x &+ a
}

obj = Foo.new(2)
f.call(obj)
