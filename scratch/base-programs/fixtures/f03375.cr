require "prelude"

@[Extern]
struct Foo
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
