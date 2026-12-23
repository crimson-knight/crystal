lib LibFoo
  struct Foo
    x : Int32
  end
end

class Foo
  def to_unsafe
    'a'
  end
end

foo = LibFoo::Foo.new
foo.x = Foo.new
