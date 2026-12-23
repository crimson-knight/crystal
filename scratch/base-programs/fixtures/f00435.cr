module Moo
end

class Foo
end

class Bar < Foo
  include Moo
end

class Baz < Foo
  include Moo
end

f = Foo.new || Bar.new || Baz.new
f.as(Moo)
