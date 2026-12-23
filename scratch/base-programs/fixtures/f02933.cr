require "prelude"

lib LibC
  union Foo
    x : ->
  end
end

foo = LibC::Foo.new
foo.x = -> { }
