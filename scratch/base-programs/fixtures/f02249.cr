module Moo
end

class Foo
  include Moo
end

class Bar < Foo
end

class Baz < Bar
end

alias Alias = Moo

def foo(x : Alias)
  1
end

foo(Baz.new.as(Bar))
