require "prelude"

lib LibFoo
  struct Foo
    x : Int32 -> Int32
  end
end

struct LibFoo::Foo
  def set(f)
    @x = f
  end
end

foo = LibFoo::Foo.new
foo.set(->(x : Int32) { x + 1 })
foo.x.call(1)
