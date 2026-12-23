require "prelude"

lib LibC
  struct Foo
    x : ->
  end
end

foo = LibC::Foo.new
foo.x = -> { }
