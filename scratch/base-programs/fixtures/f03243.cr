class Foo
end

class Bar
end

def something(x : Foo)
  1
end

def something(x : Bar)
  2
end

foo = 1 == 1 ? Foo.new : Pointer(Int32).new(0_u64).as(Bar)
something(foo)
