class Foo(N)
end

struct SomeStruct
  @field : Int32 = 0
end

class Bar(T)
  @x = Foo(offsetof(SomeStruct, @field)).new
end
