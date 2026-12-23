@[Extern]
struct Foo
  @unused = uninitialized Int64

  def initialize(@x : Int32, @y : Int32, @z : Int32)
  end
end

f = ->(foo : Foo) {
  Foo.new(foo.@x, foo.@y &* 2, foo.@z &* 3)
}

foo = f.call(Foo.new(100, 20, 3))
foo.@x &+ foo.@y &+ foo.@z
