require "prelude"

def foo(type, *args)
  foo 1, args.to_a
end

foo "foo", 1
