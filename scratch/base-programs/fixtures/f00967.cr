@[Extern]
struct Foo
end

lib LibFoo
  fun foo(x : Foo) : Foo
end

foo = Foo.new
LibFoo.foo(foo)
