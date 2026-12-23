require "prelude"

class Foo
  property! x : Int32
end

a = [1, 2, 3]
b = a.map { Foo.new.x.as(Int32) }

Foo.new.x = 1
b
