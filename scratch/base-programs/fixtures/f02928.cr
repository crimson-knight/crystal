lib LibFoo
  struct Foo
    x : Int32
  end
end

class Foo
  def to_unsafe
    123
  end
end

foo = LibFoo::Foo.new
foo.x = Foo.new
foo.x
