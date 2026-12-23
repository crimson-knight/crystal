class Bar
end

@[Extern]
struct Foo
  @x = uninitialized Bar
end
