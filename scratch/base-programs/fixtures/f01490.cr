lib LibC
  fun foo(x : Int32, ...)
end

class Foo
end

LibC.foo 1, Foo.new
