class Foo
  def bar
    1
  end
end

class Bar
  def bar
    2
  end
end

foo = 1 == 1 ? Foo.new : Pointer(Int32).new(0_u64).as(Bar)
foo.bar
