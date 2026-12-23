require "prelude"

abstract struct Foo
  @x = 1
end

struct A < Foo
  @y = 2
end

A.as(Foo.class).new
