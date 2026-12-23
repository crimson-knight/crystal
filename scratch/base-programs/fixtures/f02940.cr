lib LibFoo
  union Foo
    char : Char
    int : Int32
  end
end

struct LibFoo::Foo
  def read_int
    @int
  end
end

foo = LibFoo::Foo.new
foo.int = 42
foo.read_int
