require "prelude"

class Foo
end

class Bar < Foo
end

def foo(&block : Array(Foo) -> Foo)
  block
end

f = ->(x : Array(Foo)) {}
f.call [Bar.new]
