enum Foo
  A
end

lib LibC
  fun foo(x : Foo)
end

LibC.foo(Foo::A)
