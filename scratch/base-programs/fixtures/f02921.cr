require "prelude"

lib LibC
  struct Foo
    x : ->
  end
end

foo = Pointer(LibC::Foo).malloc(1)
foo.value.x = -> { }
