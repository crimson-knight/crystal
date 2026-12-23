@[Extern]
struct Foo
  @x = uninitialized Int32
end

lib LibFoo
  fun foo(x : Foo) : Float64
end

LibFoo.foo(Foo.new)
