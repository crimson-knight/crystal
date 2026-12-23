class Foo(N)
end

class Bar(T)
  @x = Foo(sizeof(T)).new
end
