class Foo
  @x : Int32

  def initialize
    @x = yield 1
  end

  def x
    @x
  end
end

foo = Foo.new do |a|
  a &+ 1
end
foo.x
