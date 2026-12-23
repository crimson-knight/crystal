require "prelude"

@[Extern(union: true)]
struct Foo
  @y = uninitialized Float64
  @x = uninitialized -> Int32

  def set
    @x = ->{ 42 }
  end

  def get
    @x.call
  end
end

foo = Foo.new
foo.set
foo.get
